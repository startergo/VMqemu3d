/*
 * r5xx_exec: frontend services for Optics' Metal executor (executor.h), for the QEMU ati-r5xx-stub.
 * The service semantics follow Ptolemy's frontend.c (commit fd196a0) for its R300 device:
 *   gpu_read/gpu_write  as gpu_copy: VRAM bytes the GPU may own are materialized first, except inside the executor
 *                       (frontend.c in_executor); GART through the host.
 *   job/timeline_*      as frontend.c (pt_r2_timeline_* with 64 batches).
 *   io                  pt_r2_io over VRAM only (PtR2IoConfig.address without map_page, as frontend.c).
 * Differences, all because QEMU/TCG has no HVF page guard:
 *   protect             accepts every guard change without protecting pages: CPU writes reach the executor through
 *                       r5xx_exec_vram_written (the stub's dirty-log scan), CPU reads of GPU-owned VRAM are not trapped.
 *   cpu_sync            no CPU view of VRAM exists (0).
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "options.h"
#include "r5xx_exec.h"
#include "executor.h"
#include "io.h"
#include "timeline.h"
#include "r300_state.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct PtRadeon {
    R5xxExecHost host;
    OpticsR300State *r300;
    PtR2Io *io;
    PtR2Timeline *tl;
    uint64_t issued;
    void *exec;
    int in_executor;
    R5xxExecStats stats;
};
struct R5xxExec { struct PtRadeon d; };

static OpticsExecutor ops;

void optics_frontend_set_executor(const OpticsExecutor *e) { if (e) ops = *e; else memset(&ops, 0, sizeof ops); }
int optics_trace(void) { return (int)optics_opt(OPT_TRACE); }
void optics_frontend_wake(PtRadeon *d) { if (d && d->host.wake) d->host.wake(d->host.opaque); }
uint32_t optics_frontend_register(const PtRadeon *d, uint32_t a) { return d && a < 0x10000 ? d->host.regs[a / 4] : 0; }
int optics_frontend_vram_offset(const PtRadeon *d, uint64_t gpu, uint64_t *off)
{
    if (!d || gpu >= d->host.vram_bytes) return 0;   /* the stub's MC_FB_LOCATION puts VRAM at GPU address 0 */
    *off = gpu;
    return 1;
}
void optics_frontend_cpu_vram(const PtRadeon *d, uint64_t *accesses, uint64_t *bytes) { (void)d; *accesses = 0; *bytes = 0; }
PtR2Io *optics_frontend_io(PtRadeon *d) { return d ? d->io : NULL; }
int optics_frontend_cpu_sync(PtRadeon *d, uint64_t off, uint64_t n) { (void)d; (void)off; (void)n; return 0; }
uint64_t optics_frontend_job(PtRadeon *d) { uint64_t s = d && d->tl ? pt_r2_timeline_issue(d->tl) : 0; if (s) d->issued = s; return s; }
int optics_frontend_timeline_submit(PtRadeon *d, PtR2TimelineToken *t) { return d && d->tl && pt_r2_timeline_submit(d->tl, d->issued, t) == PT_R2_READY; }
void optics_frontend_timeline_complete(PtRadeon *d, PtR2TimelineToken t, int success) { if (d && d->tl) (void)pt_r2_timeline_complete(d->tl, t, success); }

static int own_check(PtRadeon *d, uint64_t off, uint64_t n, int write)
{
    if (!ops.materialize || !n) return 0;
    d->stats.materialize_calls++;
    if (!ops.materialize(d->exec, d, off, off + n, write)) return 0;
    d->stats.materialize_failures++;
    return -1;
}

static int gpu_copy(PtRadeon *d, uint64_t gpu, uint8_t *b, size_t n, int write)
{
    while (n) {
        size_t k;
        if (gpu < d->host.vram_bytes) {
            k = d->host.vram_bytes - gpu < n ? (size_t)(d->host.vram_bytes - gpu) : n;
            if (!d->in_executor && own_check(d, gpu, k, write)) return 0;
            if (write) memcpy(d->host.vram + gpu, b, k); else memcpy(b, d->host.vram + gpu, k);
        } else {
            k = 4096 - (gpu & 4095); if (k > n) k = n;
            if (!(write ? d->host.gart_write(d->host.opaque, gpu, b, k) : d->host.gart_read(d->host.opaque, gpu, b, k))) return 0;
        }
        gpu += k; b += k; n -= k;
    }
    return 1;
}
int optics_frontend_gpu_read(PtRadeon *d, uint64_t gpu, void *buf, size_t n) { return d && gpu_copy(d, gpu, buf, n, 0); }
int optics_frontend_vram_raw(PtRadeon *d, uint64_t offset, void *buf, size_t n, int write) {
    if (!d || offset > d->host.vram_bytes || n > d->host.vram_bytes - offset) return 0;
    memcpy(write ? (void *)(d->host.vram + offset) : buf, write ? buf : (const void *)(d->host.vram + offset), n);
    return 1;
}
int optics_frontend_gpu_write(PtRadeon *d, uint64_t gpu, const void *buf, size_t n) { return d && gpu_copy(d, gpu, (void *)buf, n, 1); }
static int fetch_gpu(void *o, uint64_t gpu, void *buf, size_t n) { return gpu_copy(o, gpu, buf, n, 0); }

static int io_protect(void *o, int ram, uint64_t page, PtR2IoGuard g) { (void)o; (void)ram; (void)page; (void)g; return 1; }
static void io_written(void *o, int ram, uint64_t physical, size_t n) { (void)o; (void)ram; (void)physical; (void)n; }

R5xxExec *r5xx_exec_create(const R5xxExecHost *host, const char **why)
{
    R5xxExec *x;
    PtRadeon *d;
    if (!host || !host->vram || !host->vram_bytes || !host->regs || !host->gart_read || !host->gart_write) { *why = "bad host"; return NULL; }
    optics_options_freeze();   /* creation-time options (options.c INIT) stay as they are from here on */
    x = calloc(1, sizeof *x);
    if (!x) { *why = "out of memory"; return NULL; }
    d = &x->d;
    d->host = *host;
    optics_frontend_set_executor(optics_metal_executor());
    d->r300 = optics_r300_state_create(1);
    PtR2IoConfig ic = { .address = { .fb_length = host->vram_bytes, .generation = 1, .vram = host->vram, .vram_bytes = host->vram_bytes },
                        .pages = 1u << 16, .transfers = 4096, .snapshot_bytes = 64u << 20,
                        .protect = io_protect, .context = d, .written = io_written };
    d->io = pt_r2_io_create(&ic);
    d->tl = pt_r2_timeline_create(64, 1, 64);
    if (!d->r300 || !d->io || !d->tl || !ops.create || !ops.draw) { *why = "executor state allocation"; r5xx_exec_destroy(x); return NULL; }
    d->exec = ops.create(d);
    if (!d->exec) { *why = "Metal executor creation"; r5xx_exec_destroy(x); return NULL; }
    return x;
}

void r5xx_exec_destroy(R5xxExec *x)
{
    if (!x) return;
    PtRadeon *d = &x->d;
    if (d->exec && ops.destroy) ops.destroy(d->exec, d);
    if (d->tl) pt_r2_timeline_destroy(d->tl);
    if (d->io) pt_r2_io_destroy(d->io);
    if (d->r300) optics_r300_state_destroy(d->r300);
    free(x);
}

void r5xx_exec_reg(R5xxExec *x, uint32_t reg, uint32_t val) { (void)optics_r300_write(x->d.r300, reg, val); }

int r5xx_exec_draw(R5xxExec *x, uint8_t opcode, const uint32_t *payload, uint32_t n, const char **why)
{
    PtRadeon *d = &x->d;
    const uint32_t *reg = d->host.regs;
    OpticsDraw draw;
    OpticsAos aos;
    int result = OPTICS_EXEC_REFUSED;

    *why = "draw not built";
    d->stats.draws++;
    memset(&aos, 0, sizeof aos);
    aos.count = reg[0x20c0 / 4] & 31; if (aos.count > 16) aos.count = 16;
    for (uint32_t k = 0; k < aos.count; k++) {
        uint32_t attr = reg[(0x20c4 + 12 * (k / 2)) / 4] >> (16 * (k & 1));
        uint64_t vo;
        aos.array[k].components = attr & 0x7f; aos.array[k].stride = attr >> 8 & 0x7f;
        aos.array[k].offset = reg[(0x20c8 + 12 * (k / 2) + 4 * (k & 1)) / 4];
        if (optics_frontend_vram_offset(d, aos.array[k].offset, &vo)) aos.local |= 1u << k;
    }
    int built = optics_draw_build(&draw, reg, d->r300, opcode, payload, n, &aos, fetch_gpu, d, why);
    if (built) {
        draw.defer = 1;             /* a draw whose shader is not compiled yet comes back BUSY */
        d->in_executor = 1;
        result = ops.draw(d->exec, d, &draw, why);
        d->in_executor = 0;
        if (result == OPTICS_EXEC_DONE) (void)optics_frontend_job(d);
    }
    optics_draw_free(&draw);   /* the builder zeroes first: a failed build is freed too */
    if (result == OPTICS_EXEC_DONE) { d->stats.done++; return R5XX_EXEC_DONE; }
    if (result == OPTICS_EXEC_FAILED) { d->stats.failed++; return R5XX_EXEC_FAILED; }
    if (result == OPTICS_EXEC_BUSY) return R5XX_EXEC_BUSY;
    d->stats.refused++;
    snprintf(d->stats.last_refusal, sizeof d->stats.last_refusal, "%s", *why ? *why : "");
    return R5XX_EXEC_REFUSED;
}

int r5xx_exec_clear(R5xxExec *x, uint64_t gpu, int plane) { return ops.clear ? ops.clear(x->d.exec, &x->d, gpu, plane) : -1; }
int r5xx_exec_materialize(R5xxExec *x, uint64_t start, uint64_t end, int write)
{
    if (!x || end <= start) return 0;
    return own_check(&x->d, start, end - start, write);
}
int r5xx_exec_vram_written(R5xxExec *x, uint64_t off, uint64_t n)
{
    if (!x || !n) return 0;
    x->d.stats.vram_writes_seen++;
    /* the fault path's other half: the scan saw the write after the fact, so cached GPU copies of those
     * bytes are stale (io_protect can't fault in TCG; without this the texture cache serves them forever) */
    if (!x->d.in_executor && ops.written) ops.written(x->d.exec, &x->d, off, off + n);
    return pt_r2_io_before_physical(x->d.io, 0, off, (size_t)n, 1) == PT_R2_IO_OK ? 0 : -1;
}
int r5xx_exec_vram_written_runs(R5xxExec *x, const uint64_t *runs, size_t n)
{
    int r = 0;
    if (!x || !n) return 0;
    x->d.stats.vram_writes_seen += n;
    if (!x->d.in_executor) {
        if (ops.written_runs) ops.written_runs(x->d.exec, &x->d, runs, n);
        else if (ops.written) for (size_t i = 0; i < n; i++) ops.written(x->d.exec, &x->d, runs[2 * i], runs[2 * i + 1]);
    }
    for (size_t i = 0; i < n; i++)
        if (runs[2 * i + 1] > runs[2 * i] &&
            pt_r2_io_before_physical(x->d.io, 0, runs[2 * i], (size_t)(runs[2 * i + 1] - runs[2 * i]), 1) != PT_R2_IO_OK) r = -1;
    return r;
}
int r5xx_exec_fence(R5xxExec *x)
{
    int r = ops.fence ? ops.fence(x->d.exec, &x->d) : OPTICS_FENCE_DONE;
    x->d.stats.fences++;
    if (r == OPTICS_FENCE_PENDING) x->d.stats.fences_pending++;
    return r == OPTICS_FENCE_DONE ? 0 : r == OPTICS_FENCE_PENDING ? 1 : -1;
}
int r5xx_exec_poll(R5xxExec *x) { return ops.poll ? ops.poll(x->d.exec, &x->d) : 0; }
void r5xx_exec_stats(const R5xxExec *x, R5xxExecStats *s) { *s = x->d.stats; }
const char *r5xx_exec_device_name(const R5xxExec *x) { (void)x; return "Metal (Optics executor)"; }
int r5xx_exec_draw_eg(R5xxExec *x, const struct EgMetalDraw *md, char *why, size_t why_len)
{
    PtRadeon *d = &x->d;
    int r;
    d->stats.draws++;
    if (!ops.draw_eg) { snprintf(why, why_len, "no evergreen path"); d->stats.refused++; return -1; }
    d->in_executor = 1;
    r = ops.draw_eg(d->exec, d, md, why, why_len);
    d->in_executor = 0;
    if (r == OPTICS_EXEC_DONE) { (void)optics_frontend_job(d); d->stats.done++; return 0; }
    if (r == OPTICS_EXEC_FAILED) d->stats.failed++; else d->stats.refused++;
    snprintf(d->stats.last_refusal, sizeof d->stats.last_refusal, "%s", why);
    return -1;
}
uint64_t r5xx_exec_issued(const R5xxExec *x) { return x->d.issued; }
uint64_t r5xx_exec_gpu_done(const R5xxExec *x) { return pt_r2_timeline_gpu_done(x->d.tl); }
int r5xx_exec_eg_clear_depth(R5xxExec *x, uint64_t key, uint32_t w, uint32_t h, float value)
{
    return ops.eg_clear_depth ? ops.eg_clear_depth(x->d.exec, &x->d, key, w, h, value) : -1;
}
