/*
 * Metal draw executor for ati-evergreen-stub: render targets and textures are VRAM ranges viewed as linear Metal
 * textures of the guest's no-copy VRAM buffer.
 *
 * Surface layout: the stub keeps every colour buffer, texture and scanout surface linear with the pitch the guest
 * programmed, whatever tiling mode it asked for.  All those surfaces are written and read only by this executor and
 * the scanout viewer, so the layout only has to be consistent between them; a guest CPU write into a surface it
 * believes is tiled would show up scrambled (none seen in the 2026-11-03 capture).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef ATI_EVERGREEN_METAL_H
#define ATI_EVERGREEN_METAL_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include "ati-evergreen-shader.h"

typedef struct EgMetal EgMetal;

enum { EGM_BGRA8, EGM_RGBA8, EGM_R16, EGM_R8, EGM_RG8, EGM_B5G6R5, EGM_R32F, EGM_RGBA32F, EGM_R32UI, EGM_RGBA32UI, EGM_R8UI,
       EGM_RGBA16F,
       EGM_NONE /* no colour output (depth-only draw): a private dummy target, nothing written */ };

/* integer formats: read and written as raw bits (no conversion, no blending) */
static inline int egm_is_int(int f) { return f == EGM_R32UI || f == EGM_RGBA32UI || f == EGM_R8UI; }

typedef struct EgMetalSurface {
    uint64_t off;                   /* VRAM byte offset */
    uint32_t pitch;                 /* bytes per row */
    uint32_t w, h;
    int fmt;                        /* EGM_* */
    const void *host;               /* data in guest system memory: uploaded (off unused); a render target in
                                     * system memory is read back into rt_host after the draw */
    /* a texture in guest system memory, without the upload above: */
    int gram;                       /* read in place: a linear view of guest RAM at byte gram_off
                                     * (eg_metal_set_guest_ram), the pages being contiguous in guest RAM */
    uint64_t gram_off;
    void *hostbuf;                  /* or gathered into this Metal buffer (eg_metal_buf_new) at offset 0 */
    /* a mipmapped texture in VRAM: levels 1..nlev-1 from VRAM offset mip_off (SQ_TEX_RESOURCE_WORD3), laid out
     * as Apple's driver writes them: each level's width and height rounded up to a power of two (at least 8),
     * level after level (measured from the surfaces its mip-generation blits read and write); lw x lh is the
     * declared level-0 size.  nlev <= 1: level 0 only */
    uint64_t mip_off;
    uint32_t nlev, lw, lh;
    int mip_fresh;                  /* nothing written over the levels since the last fill: reuse it */
} EgMetalSurface;

/* bytes of mip levels 1..nlev-1 from mip_off (the layout described at EgMetalSurface.mip_off) */
static inline uint64_t egm_mip_bytes(uint32_t lw, uint32_t lh, uint32_t nlev, uint32_t bpp)
{
    uint64_t n = 0;
    for (uint32_t l = 1; l < nlev && l < 15; l++) {
        uint32_t w = lw >> l ? lw >> l : 1, h = lh >> l ? lh >> l : 1, pw = 8, ph = 8;
        while (pw < w) {
            pw <<= 1;
        }
        while (ph < h) {
            ph <<= 1;
        }
        n += (uint64_t)pw * ph * bpp;
    }
    return n;
}

typedef struct EgMetalDraw {
    int nomerge;                    /* open a render pass of its own (pass-merge=off) */
    uint64_t key;                   /* identifies msl (programs); 0 = no cache */
    const char *msl;
    EgMetalSurface rt;
    void *rt_host;                  /* render target in guest system memory: pitch * h bytes, in and out */
    uint32_t scissor[4];            /* x, y, w, h */
    /* pixels the draw lands right of the target's origin: a linear target whose address is not 256-byte aligned
     * (CB_COLOR0_VIEW SLICE_START, see ati-evergreen-stub.c); what passes the row's end goes on the next row */
    uint32_t xshift;
    uint32_t write_mask;            /* CB_TARGET_MASK[3:0] */
    uint32_t blend;                 /* CB_BLEND0_CONTROL (bit 30 enable) */
    float blend_color[4];           /* CB_BLEND_RED/GREEN/BLUE/ALPHA: the constant blend colour (factors 13-16) */
    int rop;                        /* 1 + CB_COLOR_CONTROL.ROP3 minterm code, pattern-less logic op; 0 = none */
    uint32_t st_ctl;                /* DB_STENCIL_CONTROL 0x28410: func [3:0], fail [6:4], zpass [10:8], zfail [14:12]; _BF at +12 bits */
    uint32_t st_refmask;            /* DB_STENCILREFMASK 0x28430: ref [7:0], test mask [15:8], write mask [23:16] */
    uint32_t st_refmask_bf;         /* DB_STENCILREFMASK_BF 0x28434, back face */
    int ntex;
    EgMetalSurface tex[EGX_MAX_TEX];
    uint32_t samp[EGX_MAX_TEX];     /* SQ_TEX_SAMPLER_WORD0 */
    uint32_t samp1[EGX_MAX_TEX];    /* SQ_TEX_SAMPLER_WORD1: MIN_LOD [11:0], MAX_LOD [23:12], lod x 256 */
    int unnorm[EGX_MAX_TEX];
    int cube[EGX_MAX_TEX];          /* a cube map: 6 faces one under the other, tdim[i][3] / 6 rows apart */
    uint32_t tsw[EGX_MAX_TEX][4];   /* DST_SEL per texture */
    uint32_t tdim[EGX_MAX_TEX][4];  /* declared width, height; tex[i].w, h (cut to the rows that exist) */
    /* the vertex shader's textures (float formats), same meaning as above */
    int nvtex;
    EgMetalSurface vtex[EGX_MAX_TEX];
    uint32_t vsamp[EGX_MAX_TEX];
    int vunnorm[EGX_MAX_TEX];
    uint32_t vtsw[EGX_MAX_TEX][4];
    uint32_t vtdim[EGX_MAX_TEX][4];
    uint32_t osw[4];                /* colour output channel selection (component swap of the target) */
    const void *cf;                 /* 512 float4: PS constants 0..255, VS 256..511 */
    const void *kcv, *kcp;          /* VS / PS constant-buffer banks, 256 float4 each */
    size_t kcv_len, kcp_len;
    const void *vb;
    size_t vb_len;
    EgxVArgs va;
    const void *ix;                 /* index buffer of an indexed draw (va.idx) */
    size_t ix_len;
    /* fetch / index buffers read in place through the VRAM buffer (offsets in va / pva) instead of vb, pvb, ix */
    int vb_vram, pvb_vram, ix_vram;
    void *vb_buf, *pvb_buf, *ix_buf; /* vb-copy cache: Metal buffers bound in place of the bytes above */
    const void *pvb;                /* pixel-shader fetch buffers and their table */
    size_t pvb_len;
    EgxVArgs pva;
    uint32_t nverts;                /* Metal vertices */
    int lines;                      /* Metal line list (LINESTRIP segments) instead of triangles */
    /* depth: a private Metal depth texture per DB_Z_WRITE_BASE (never mirrored to VRAM) */
    uint64_t zkey;                  /* 0 = no depth buffer */
    uint32_t zw, zh;
    int ztest, zwrite;
    uint32_t zfunc;                 /* DB_DEPTH_CONTROL.ZFUNC: 0 never 1 less 2 equal 3 lequal 4 greater ... 7 always */
    uint32_t cull;                  /* PA_SU_SC_MODE_CNTL [0] cull front, [1] cull back, [2] front face is CW */
} EgMetalDraw;

/* wait for all committed draws (eg_metal_draw returns once its draw is queued) */
void eg_metal_sync(EgMetal *m);
/* command buffers that failed (counted when waited for) */
uint64_t eg_metal_errors(EgMetal *m);
/* sequence number signalled by the last committed command buffer, and the highest one the GPU has finished */
uint64_t eg_metal_seq(EgMetal *m);
uint64_t eg_metal_done(EgMetal *m);
/* commit the draws queued so far (they are batched into one command buffer until then) */
void eg_metal_flush(EgMetal *m);
/* mipmapped textures filled and reused since the last call (perf line) */
void eg_metal_mip_stats(EgMetal *m, uint64_t *fills, uint64_t *reuses);
/* guest RAM as one no-copy Metal buffer, so textures the GART maps there can be viewed in place; false if Metal
 * refuses it (alignment, maxBufferLength), and textures in system memory are then gathered */
bool eg_metal_set_guest_ram(EgMetal *m, void *base, uint64_t len);
/* a shared Metal buffer of len bytes for a texture gathered from guest memory (its CPU address in *contents);
 * released with eg_metal_buf_free once the draw is encoded (the texture made from it keeps it alive) */
void *eg_metal_buf_new(EgMetal *m, size_t len, void **contents);
void eg_metal_buf_free(void *b);
/* the same when the open batch is at least `ns` old */
void eg_metal_flush_old(EgMetal *m, uint64_t ns);
/* block until the GPU has finished sequence number `seq` (safe without the caller's lock: reads only the event) */
void eg_metal_wait(EgMetal *m, uint64_t seq);
/* cb(opaque) is called (on a Metal thread) once the GPU has finished sequence number `seq` */
void eg_metal_notify(EgMetal *m, uint64_t seq, void (*cb)(void *), void *opaque);
/* running totals: command buffers committed, waits, wall ns blocked waiting, summed GPU ns */
void eg_metal_stats(EgMetal *m, uint64_t *cbs, uint64_t *syncs, uint64_t *wait_ns, uint64_t *gpu_ns,
                    uint64_t *passes);
/*
 * depth buffer `zkey` written into VRAM at byte offset `off` (pitch in bytes) as 16-bit unorm or (f32) float, on the
 * GPU and queued like a draw; *tw x *th is what was written.  0, or -1 when the buffer does not exist.
 */
int eg_metal_depth_to_vram(EgMetal *m, uint64_t zkey, int f32, uint64_t off, uint32_t pitch, uint32_t w, uint32_t h,
                           uint32_t *tw, uint32_t *th);
/* depth buffer `zkey` as floats (malloc'd, *w x *h), or NULL when it does not exist */
float *eg_metal_read_depth(EgMetal *m, uint64_t zkey, uint32_t *w, uint32_t *h);
/* fill depth buffer `zkey` (created at zw x zh when new) with `value` */
int eg_metal_clear_depth(EgMetal *m, uint64_t zkey, uint32_t zw, uint32_t zh, float value);
EgMetal *eg_metal_create(void *vram, uint64_t vram_size, const char **why);
void eg_metal_destroy(EgMetal *m);
void eg_metal_set_rt_private(EgMetal *m);
void eg_metal_set_cb_chain(EgMetal *m, int on);
void eg_metal_set_fence(EgMetal *m, int on);
void eg_metal_set_latency_critical(int on);
void eg_metal_rt_stats(EgMetal *m, uint64_t *load, uint64_t *store, uint64_t *created);
/* display snapshot (Route B): the viewer asks for GPU snapshots of one target; valid after snap_seq completes */
void eg_metal_snap_want(EgMetal *m, uint64_t off);
const void *eg_metal_snap_get(EgMetal *m, uint64_t *seq, uint64_t *off, uint32_t *w, uint32_t *h, uint32_t *pitch, uint32_t *bpp);
const char *eg_metal_device_name(EgMetal *m);
/* Optics executor (r5xx/optics/eg_exec.c) only: GPU-owned surfaces over VRAM [off, off+n) are written back before
 * the device's CPU side, 2D engine or scanout reads (write=0) or modifies (write=1) them, and VRAM written behind the
 * executor (the dirty scan: n pairs start, end) drops the GPU copies.  0 = VRAM is current / ok. */
int eg_metal_materialize(EgMetal *m, uint64_t off, uint64_t n, int write);
int eg_metal_written_runs(EgMetal *m, const uint64_t *runs, size_t n);
/* 0 on success; otherwise why is filled.  *gpu_us gets the command buffer's wall time. */
int eg_metal_draw(EgMetal *m, const EgMetalDraw *d, char *why, size_t why_len, uint64_t *gpu_us, int *compiled);

#endif
