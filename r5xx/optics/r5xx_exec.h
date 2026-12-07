/*
 * r5xx_exec: Optics' R300 draw decoder and Metal executor (frontend_metal.mm, renderer.mm) behind a C interface for
 * the QEMU ati-r5xx-stub device.  This file and r5xx_exec.c supply the frontend services executor.h asks for
 * (register file, VRAM offsets, GPU reads/writes, completion ledger, VRAM page ownership) that Ptolemy's frontend.c
 * provides in Ptolemy; the stub keeps its own CP, 2D engine and display.
 *
 * Threading: every call except the host's wake callback is made by the device owner (QEMU: with the BQL held).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef R5XX_EXEC_H
#define R5XX_EXEC_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct R5xxExec R5xxExec;
typedef struct {
    void *opaque;
    uint8_t *vram;                  /* host pointer of VRAM (GPU addresses 0 .. vram_bytes-1), host-page aligned */
    size_t vram_bytes;
    const uint32_t *regs;           /* the device's live MMIO register file, 0x10000 bytes */
    /* GPU addresses outside VRAM (PCIe GART into guest RAM): 1 = done, 0 = unmapped */
    int (*gart_read)(void *opaque, uint64_t gpu, void *buf, size_t n);
    int (*gart_write)(void *opaque, uint64_t gpu, const void *buf, size_t n);
    /* any thread: GPU work completed; the owner should call r5xx_exec_poll soon */
    void (*wake)(void *opaque);
} R5xxExecHost;

/* BUSY: not drawn yet, its shader compiles on Metal's threads; the host keeps the packet and runs it again after the
 * wake callback (Ptolemy's deferred draw: a first compile of 100-400 ms no longer holds the device lock). */
enum { R5XX_EXEC_DONE, R5XX_EXEC_REFUSED, R5XX_EXEC_FAILED, R5XX_EXEC_BUSY };

typedef struct {
    uint64_t draws, done, refused, failed, materialize_calls, materialize_failures, vram_writes_seen;
    uint64_t fences, fences_pending;
    char last_refusal[160];
} R5xxExecStats;

/* NULL with *why on failure (no Metal device, allocation). */
R5xxExec *r5xx_exec_create(const R5xxExecHost *host, const char **why);
void r5xx_exec_destroy(R5xxExec *x);
/* A register write the CP or the CPU made, after the device stored it: the 3D state shadow (Optics r300_state). */
void r5xx_exec_reg(R5xxExec *x, uint32_t reg, uint32_t val);
/* One draw packet (type-3 0x34 VBUF_2, 0x35 IMMD_2, 0x36 INDX_2): payload = the packet's n dwords.  why: a static
 * or executor-owned string for REFUSED/FAILED. */
int r5xx_exec_draw(R5xxExec *x, uint8_t opcode, const uint32_t *payload, uint32_t n, const char **why);
/* Fast clear (type-3 0x32/0x33 forms in Ptolemy): a buffer by GPU address, plane 1 colour / 2 depth. 0 accepted. */
int r5xx_exec_clear(R5xxExec *x, uint64_t gpu, int plane);
/* Before the CPU, the 2D engine or the display touches VRAM [start, end): GPU-produced bytes are written back
 * (write: the access modifies them, GPU copies are dropped).  0 = VRAM is current. */
int r5xx_exec_materialize(R5xxExec *x, uint64_t start, uint64_t end, int write);
/* After VRAM [off, off+n) was written behind the executor (2D engine, CPU writes seen by dirty logging):
 * versions of GPU copies of those pages advance, so cached textures are uploaded again. 0 = ok. */
int r5xx_exec_vram_written(R5xxExec *x, uint64_t off, uint64_t n);
/* The same for all runs of one dirty-log scan at once (runs: n pairs start, end). Required for CPU writes: a GPU-owned
 * surface under several runs is exported once with all of their bytes kept. 0 = ok. */
int r5xx_exec_vram_written_runs(R5xxExec *x, const uint64_t *runs, size_t n);
/* Completion point (scratch write, end of an IB): commits the GPU work so far; never blocks.
 * 0 done, 1 pending (wake follows), -1 failed. */
int r5xx_exec_fence(R5xxExec *x);
int r5xx_exec_poll(R5xxExec *x);
void r5xx_exec_stats(const R5xxExec *x, R5xxExecStats *s);
const char *r5xx_exec_device_name(const R5xxExec *x);
/* Evergreen (ati-evergreen-stub through eg_exec.c): one translated draw on the same executor, owned surfaces and
 * texture cache (frontend_eg.inc); 0 drawn, else why is filled.  Depth buffer `key` filled with value. */
struct EgMetalDraw;
int r5xx_exec_draw_eg(R5xxExec *x, const struct EgMetalDraw *d, char *why, size_t why_len);
int r5xx_exec_eg_clear_depth(R5xxExec *x, uint64_t key, uint32_t w, uint32_t h, float value);
/* timeline positions: the last job issued (one per executed draw) and the last one the GPU completed (poll first;
 * jobs reach the GPU's ledger at r5xx_exec_fence) */
uint64_t r5xx_exec_issued(const R5xxExec *x);
uint64_t r5xx_exec_gpu_done(const R5xxExec *x);

/* Optics options (options.c; the OPTICS_* / EG_OPTICS_* environment variables until 2026-11-13), one table for the
 * process.  Scopes: DIAG the log switches behind ati-r5xx-stub "diag", R5XX ati-r5xx-stub "optics", EG
 * ati-evergreen-stub "optics".  set: "name=value,…" ('_' and '-' alike; a piece without '=' continues the previous
 * string value); 0, or -1 with err filled and nothing changed (unknown name, not an integer, or a creation-time
 * option changed once an executor exists).  get: "name=value,…" of every option in scope, snprintf-style length.
 * env_name: the environment variable an option replaced (NULL if none). */
enum { R5XX_OPT_DIAG = 1, R5XX_OPT_R5XX = 2, R5XX_OPT_EG = 4 };
int r5xx_optics_set(const char *spec, unsigned scope, char *err, size_t err_len);
size_t r5xx_optics_get(unsigned scope, char *buf, size_t len);
const char *r5xx_optics_env_name(const char *name);

#ifdef __cplusplus
}
#endif
#endif
