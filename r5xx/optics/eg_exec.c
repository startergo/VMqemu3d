/*
 * eg_exec: the ati-evergreen-stub's executor API (eg/ati-evergreen-metal.h) on Optics' Metal executor (r5xx_exec,
 * frontend_metal.mm + frontend_eg.inc), in place of ati-evergreen-metal.m.
 *
 * What changes for the stub:
 *   surfaces      render targets and sampled colour surfaces are GPU-owned Metal textures in their native format
 *                 (frontend_eg.inc), imported from VRAM on first use and written back only when something outside the
 *                 executor reads them: the stub calls eg_metal_materialize before its CPU side, the 2D engine or the
 *                 scanout reads or writes VRAM, and eg_metal_written_runs after its dirty scan saw guest CPU writes.
 *   sequence      eg_metal_seq is the last job issued (one per executed draw) on Optics' timeline; eg_metal_done the
 *                 last one the GPU completed.  done only polls; flush is the executor's fence (commit, never blocks).
 *   completion    the executor's completion wake (a Metal thread) wakes waiters and calls every registered notify
 *                 callback; a callback stays registered until done reaches its sequence (spurious calls are allowed:
 *                 the stub's callback only schedules a bottom half that reads done).
 *   system memory textures read in place (gram) or gathered (hostbuf) are passed as host pointers (uploaded per draw).
 * Not provided yet (stated, not hidden): depth export to VRAM (eg_metal_depth_to_vram returns -1, read_depth NULL),
 * Route B snapshots (snap_get NULL), private render targets (set_rt_private ignored: owned surfaces are the private
 * form), mip statistics.
 *
 * Locking: every call holds m->mu (the stub calls from the CP thread with its lock dropped in eg_wait_seq, and from
 * vCPU / viewer threads); eg_metal_wait lets m->mu go while it sleeps.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "options.h"
#include "eg/ati-evergreen-metal.h"
#include "r5xx_exec.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <time.h>

#define EG_NOTIFY_MAX 256

/* instrument (temporary): optics eg-log=FILE, the first 2000 draws' surfaces and every materialize/written call */
static FILE *eg_log(void)
{
    static FILE *f; static const char *open_path;   /* reopened when optics eg-log changes */
    const char *e = optics_opt_str(OPT_EG_LOG);
    if (e != open_path) { if (f) fclose(f); f = e ? fopen(e, "w") : NULL; open_path = e; }
    return f;
}
static unsigned eg_logged;

typedef struct { uint64_t seq; void (*cb)(void *); void *opaque; } EgNotify;

struct EgMetal {
    R5xxExec *x;
    uint32_t *regs;                 /* the R5xx host needs a register file; the evergreen path never reads it */
    pthread_mutex_t mu;             /* the executor */
    pthread_mutex_t nmu;            /* notify list and wake generation */
    pthread_cond_t woke;
    uint64_t gen;
    EgNotify nt[EG_NOTIFY_MAX];
    unsigned nn;
    uint8_t *gram;
    uint8_t *vram;
    uint64_t gram_len;
    uint64_t errors, syncs, wait_ns, flushes, flush_t;
    EgMetalDraw md;                 /* the draw with system-memory sources resolved (large: not on the stack) */
};

static int no_gart(void *o, uint64_t gpu, void *b, size_t n) { (void)o; (void)gpu; (void)b; (void)n; return 0; }
static int no_gart_w(void *o, uint64_t gpu, const void *b, size_t n) { (void)o; (void)gpu; (void)b; (void)n; return 0; }
static uint64_t now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint64_t)t.tv_sec * 1000000000u + t.tv_nsec; }

static void eg_wake(void *o)        /* Metal completion thread */
{
    EgMetal *m = o;
    EgNotify c[EG_NOTIFY_MAX];
    unsigned n;
    pthread_mutex_lock(&m->nmu);
    m->gen++;
    pthread_cond_broadcast(&m->woke);
    n = m->nn;
    memcpy(c, m->nt, n * sizeof c[0]);
    pthread_mutex_unlock(&m->nmu);
    for (unsigned i = 0; i < n; i++) c[i].cb(c[i].opaque);
}

/* under mu: poll the executor and drop notify entries the GPU has reached */
static uint64_t eg_done_locked(EgMetal *m)
{
    uint64_t d;
    if (r5xx_exec_poll(m->x) < 0) m->errors++;
    d = r5xx_exec_gpu_done(m->x);
    pthread_mutex_lock(&m->nmu);
    unsigned k = 0;
    for (unsigned i = 0; i < m->nn; i++) if (m->nt[i].seq > d) m->nt[k++] = m->nt[i];
    m->nn = k;
    pthread_mutex_unlock(&m->nmu);
    return d;
}

static uint64_t eg_vram_size;
static void eg_flush_locked(EgMetal *m)
{
    if (r5xx_exec_fence(m->x) < 0) m->errors++;
    {   /* instrument (temporary): optics eg-export=1 writes every GPU-owned surface back to VRAM at each flush (CPU waits) */
        int ex = optics_opt(OPT_EG_EXPORT) != 0;
        if (ex) (void)r5xx_exec_materialize(m->x, 0, eg_vram_size, 0);
    }
    m->flushes++;
    m->flush_t = now_ns();
}

EgMetal *eg_metal_create(void *vram, uint64_t vram_size, const char **why)
{
    EgMetal *m = calloc(1, sizeof *m);
    if (!m) { *why = "out of memory"; return NULL; }
    m->regs = calloc(1, 0x10000);
    if (!m->regs) { free(m); *why = "out of memory"; return NULL; }
    pthread_mutex_init(&m->mu, NULL);
    pthread_mutex_init(&m->nmu, NULL);
    pthread_cond_init(&m->woke, NULL);
    R5xxExecHost h = { .opaque = m, .vram = vram, .vram_bytes = vram_size, .regs = m->regs,
                       .gart_read = no_gart, .gart_write = no_gart_w, .wake = eg_wake };
    m->x = r5xx_exec_create(&h, why);
    if (!m->x) { free(m->regs); free(m); return NULL; }
    m->flush_t = now_ns();
    eg_vram_size = vram_size;
    m->vram = vram;
    return m;
}

void eg_metal_destroy(EgMetal *m)
{
    if (!m) return;
    r5xx_exec_destroy(m->x);
    free(m->regs);
    free(m);
}

const char *eg_metal_device_name(EgMetal *m) { return r5xx_exec_device_name(m->x); }
void eg_metal_set_rt_private(EgMetal *m) { (void)m; }
void eg_metal_set_cb_chain(EgMetal *m, int on) { (void)m; (void)on; }
void eg_metal_set_fence(EgMetal *m, int on) { (void)m; (void)on; }
void eg_metal_set_latency_critical(int on) { (void)on; }   /* not in the Optics build yet */   /* old-executor switch: no chain here */

bool eg_metal_set_guest_ram(EgMetal *m, void *base, uint64_t len)
{
    pthread_mutex_lock(&m->mu);
    m->gram = base;
    m->gram_len = len;
    pthread_mutex_unlock(&m->mu);
    return base && len;
}

void *eg_metal_buf_new(EgMetal *m, size_t len, void **contents)
{
    (void)m;
    void *p = malloc(len ? len : 1);
    *contents = p;
    return p;
}
void eg_metal_buf_free(void *b) { free(b); }

/* a system-memory texture as a host pointer; 0 when its bytes are not reachable */
static int eg_resolve(EgMetal *m, EgMetalSurface *t)
{
    if (t->host) return 1;
    if (t->hostbuf) { t->host = t->hostbuf; return 1; }
    if (t->gram) {
        uint64_t n = (uint64_t)t->pitch * (t->h ? t->h : 1);
        if (!m->gram || t->gram_off > m->gram_len || n > m->gram_len - t->gram_off) return 0;
        t->host = m->gram + t->gram_off;
    }
    return 1;
}

int eg_metal_draw(EgMetal *m, const EgMetalDraw *d, char *why, size_t why_len, uint64_t *gpu_us, int *compiled)
{
    int r = -1;
    if (gpu_us) *gpu_us = 0;
    if (compiled) *compiled = 0;
    pthread_mutex_lock(&m->mu);
    {   /* instrument (temporary): optics eg-refuse=1 refuses every draw, the hooks stay */
        int rf = optics_opt(OPT_EG_REFUSE) != 0;
        if (rf) { snprintf(why, why_len, "optics eg-refuse"); pthread_mutex_unlock(&m->mu); return -1; }
    }
    m->md = *d;
    for (int i = 0; i < m->md.ntex && i < EGX_MAX_TEX; i++)
        if (!eg_resolve(m, &m->md.tex[i])) { snprintf(why, why_len, "texture %d outside guest RAM", i); goto out; }
    for (int i = 0; i < m->md.nvtex && i < EGX_MAX_TEX; i++)
        if (!eg_resolve(m, &m->md.vtex[i])) { snprintf(why, why_len, "vertex texture %d outside guest RAM", i); goto out; }
    {   /* instrument (temporary): optics eg-capture=DIR, the first draws of key 3f14d31c178caa0c into an integer target
         * (draw struct, cf, kcv, kcp, vb, pvb, ix, msl) for the offline replay (tools/eg-replay) */
        static int ncap; const char *dir = optics_opt_str(OPT_EG_CAPTURE);
        if (dir && ncap < 3 && m->md.key == 0x3f14d31c178caa0cull && egm_is_int(m->md.rt.fmt)) {
            char path[512]; FILE *f; const EgMetalDraw *q = &m->md;
#define EGCAP(name, ptr, len) do { snprintf(path, sizeof path, "%s/%d-%s.bin", dir, ncap, name); \
                if ((ptr) && (len) && (f = fopen(path, "wb"))) { fwrite((ptr), 1, (len), f); fclose(f); } } while (0)
            EGCAP("draw", q, sizeof *q);
            EGCAP("cf", q->cf, 512 * 16);
            EGCAP("kcv", q->kcv, q->kcv_len);
            EGCAP("kcp", q->kcp, q->kcp_len);
            EGCAP("vb", q->vb, q->vb_len);
            EGCAP("pvb", q->pvb, q->pvb_len);
            EGCAP("ix", q->ix, q->ix_len);
            EGCAP("msl", q->msl, q->msl ? strlen(q->msl) : 0);
#undef EGCAP
            ncap++;
        }
    }
    r = r5xx_exec_draw_eg(m->x, &m->md, why, why_len) ? -1 : 0;
    if (eg_log()) {   /* instrument (temporary): fetch formats vb_any has no case for, once per (key, stage, format) */
        static uint64_t seen[512]; static unsigned nseen;
        for (int st = 0; st < 2; st++) {
            const EgxVArgs *v = st ? &m->md.pva : &m->md.va;
            for (int i = 0; i < EGX_MAX_VB; i++) {
                uint32_t f = v->vbf[i] & 0x3f;
                if (!v->vbf[i] && !v->vbs[i]) continue;
                if (f == 0x23 || f == 0x30 || f == 0x1e || f == 0x06 || f == 0x1a || f == 0x22 || f == 0x05 || f == 0x0d || f == 0x01) continue;
                uint64_t k = m->md.key ^ ((uint64_t)st << 63) ^ ((uint64_t)f << 56);
                unsigned j; for (j = 0; j < nseen && seen[j] != k; j++) {}
                if (j < nseen || nseen >= 512) continue;
                seen[nseen++] = k;
                fprintf(eg_log(), "fmtgap key %llx %s vb%d vbf %08x vbs %u rt fmt %d %ux%u\n", (unsigned long long)m->md.key,
                        st ? "ps" : "vs", i, v->vbf[i], v->vbs[i], m->md.rt.fmt, m->md.rt.w, m->md.rt.h);
            }
        }
    }
    int eg_hit = 0;
    for (int i = 0; i < m->md.ntex; i++) eg_hit |= m->md.tex[i].off >= 0x180000 && m->md.tex[i].off < 0x968000;
    eg_hit |= (m->md.rt.off >= 0x180000 && m->md.rt.off < 0x968000) || (uint64_t)m->md.rt.w * m->md.rt.h <= 128 * 128;
    if (eg_log() && (eg_logged < 4000 || (eg_hit && eg_logged < 400000))) {
        const EgMetalDraw *q = &m->md;
        eg_logged++;
        fprintf(eg_log(), "draw %u rt %llx p %u %ux%u f %d xs %u key %llx nv %u sc %u,%u %ux%u z %llx -> %d %s\n", eg_logged,
                (unsigned long long)q->rt.off, q->rt.pitch, q->rt.w, q->rt.h, q->rt.fmt, q->xshift,
                (unsigned long long)q->key, q->nverts, q->scissor[0], q->scissor[1], q->scissor[2], q->scissor[3],
                (unsigned long long)q->zkey, r, r ? why : "");
        for (int i = 0; i < q->ntex; i++)
            fprintf(eg_log(), "  t%d %llx p %u %ux%u f %d host %d gram %d lv %u mip %llx %ux%u\n", i, (unsigned long long)q->tex[i].off,
                    q->tex[i].pitch, q->tex[i].w, q->tex[i].h, q->tex[i].fmt, !!d->tex[i].host, d->tex[i].gram, q->tex[i].nlev,
                    (unsigned long long)q->tex[i].mip_off, q->tex[i].lw, q->tex[i].lh);
        if (eg_hit && r == 0 && (uint64_t)q->rt.w * q->rt.h <= 128 * 128 && eg_logged < 400000) {
            /* pixels of the small target after the draw (exported first): rows 0 and h/2, 16 words each */
            (void)r5xx_exec_materialize(m->x, q->rt.off, q->rt.off + (uint64_t)q->rt.pitch * q->rt.h, 0);
            uint32_t ystep = egm_is_int(q->rt.fmt) ? 1 : (q->rt.h / 2 ? q->rt.h / 2 : 1);
            for (uint32_t y = 0; y < q->rt.h; y += ystep) {
                const uint32_t *px = (const uint32_t *)(m->vram + q->rt.off + (uint64_t)y * q->rt.pitch);
                fprintf(eg_log(), "  px y%u:", y);
                for (uint32_t k = 0; k < 16 && k * 4 < q->rt.pitch; k++) fprintf(eg_log(), " %08x", px[k]);
                fprintf(eg_log(), "\n");
                if (!egm_is_int(q->rt.fmt) && y >= q->rt.h / 2) break;
            }
            if (egm_is_int(q->rt.fmt)) {
                const float *cf = (const float *)q->cf + 1024;
                fprintf(eg_log(), "  vsc:");
                for (int k = 0; k < 8; k++) fprintf(eg_log(), " (%g,%g,%g,%g)", cf[4*k], cf[4*k+1], cf[4*k+2], cf[4*k+3]);
                fprintf(eg_log(), " psc0: (%g,%g,%g,%g) (%g,%g,%g,%g)\n", ((const float *)q->cf)[0], ((const float *)q->cf)[1], ((const float *)q->cf)[2], ((const float *)q->cf)[3], ((const float *)q->cf)[4], ((const float *)q->cf)[5], ((const float *)q->cf)[6], ((const float *)q->cf)[7]);
            }
            if (q->pvb_len) {
                const uint32_t *pv = q->pvb;
                fprintf(eg_log(), "  pvb len %zu vbo0 %u vbs0 %u:", q->pvb_len, q->pva.vbo[0], q->pva.vbs[0]);
                for (uint32_t k = 0; k < 8 && (k + 1) * 4 <= q->pvb_len; k++) fprintf(eg_log(), " %08x", pv[(q->pva.vbo[0] / 4) + k]);
                fprintf(eg_log(), "\n");
            }
        }
        fflush(eg_log());
    }
out:
    pthread_mutex_unlock(&m->mu);
    return r;
}

int eg_metal_clear_depth(EgMetal *m, uint64_t zkey, uint32_t zw, uint32_t zh, float value)
{
    int r;
    pthread_mutex_lock(&m->mu);
    r = r5xx_exec_eg_clear_depth(m->x, zkey, zw, zh, value);
    pthread_mutex_unlock(&m->mu);
    return r;
}

int eg_metal_depth_to_vram(EgMetal *m, uint64_t zkey, int f32, uint64_t off, uint32_t pitch, uint32_t w, uint32_t h,
                           uint32_t *tw, uint32_t *th)
{
    (void)m; (void)zkey; (void)f32; (void)off; (void)pitch; (void)w; (void)h; *tw = 0; *th = 0;
    return -1;
}
float *eg_metal_read_depth(EgMetal *m, uint64_t zkey, uint32_t *w, uint32_t *h) { (void)m; (void)zkey; *w = *h = 0; return NULL; }

uint64_t eg_metal_seq(EgMetal *m)
{
    uint64_t s;
    pthread_mutex_lock(&m->mu);
    s = r5xx_exec_issued(m->x);
    pthread_mutex_unlock(&m->mu);
    return s;
}

uint64_t eg_metal_done(EgMetal *m)
{
    uint64_t d;
    pthread_mutex_lock(&m->mu);
    d = eg_done_locked(m);
    pthread_mutex_unlock(&m->mu);
    return d;
}

void eg_metal_flush(EgMetal *m)
{
    pthread_mutex_lock(&m->mu);
    eg_flush_locked(m);
    pthread_mutex_unlock(&m->mu);
}

void eg_metal_flush_old(EgMetal *m, uint64_t ns)
{
    pthread_mutex_lock(&m->mu);
    if (now_ns() - m->flush_t >= ns) eg_flush_locked(m);
    pthread_mutex_unlock(&m->mu);
}

void eg_metal_sync(EgMetal *m) { eg_metal_wait(m, eg_metal_seq(m)); }

void eg_metal_wait(EgMetal *m, uint64_t seq)
{
    uint64_t t0 = now_ns();
    pthread_mutex_lock(&m->mu);
    if (eg_done_locked(m) >= seq) { pthread_mutex_unlock(&m->mu); return; }
    m->syncs++;
    eg_flush_locked(m);             /* the jobs up to seq reach the GPU ledger */
    for (;;) {
        pthread_mutex_lock(&m->nmu);
        uint64_t g = m->gen;
        pthread_mutex_unlock(&m->mu);
        struct timespec ts;
        clock_gettime(CLOCK_REALTIME, &ts);
        ts.tv_nsec += 2000000;      /* 2 ms: a wake lost between the poll and here costs at most this */
        if (ts.tv_nsec >= 1000000000) { ts.tv_sec++; ts.tv_nsec -= 1000000000; }
        while (m->gen == g && pthread_cond_timedwait(&m->woke, &m->nmu, &ts) == 0) {}
        pthread_mutex_unlock(&m->nmu);
        pthread_mutex_lock(&m->mu);
        if (eg_done_locked(m) >= seq) break;
        if (r5xx_exec_issued(m->x) < seq) break;   /* nothing issued up to seq (a reset) */
        eg_flush_locked(m);         /* jobs the timeline could not take at the last fence */
    }
    m->wait_ns += now_ns() - t0;
    pthread_mutex_unlock(&m->mu);
}

void eg_metal_notify(EgMetal *m, uint64_t seq, void (*cb)(void *), void *opaque)
{
    int now = 0;
    pthread_mutex_lock(&m->mu);
    if (eg_done_locked(m) >= seq) now = 1;
    else {
        pthread_mutex_lock(&m->nmu);
        unsigned i;
        for (i = 0; i < m->nn; i++) if (m->nt[i].cb == cb && m->nt[i].opaque == opaque) break;
        if (i < m->nn) { if (seq > m->nt[i].seq) m->nt[i].seq = seq; }
        else if (m->nn < EG_NOTIFY_MAX) m->nt[m->nn++] = (EgNotify){ seq, cb, opaque };
        else now = 1;               /* full: a spurious call now, the caller re-reads done */
        pthread_mutex_unlock(&m->nmu);
    }
    pthread_mutex_unlock(&m->mu);
    if (now) cb(opaque);
}

uint64_t eg_metal_errors(EgMetal *m) { return m->errors; }
void eg_metal_mip_stats(EgMetal *m, uint64_t *fills, uint64_t *reuses) { (void)m; *fills = *reuses = 0; }
void eg_metal_rt_stats(EgMetal *m, uint64_t *load, uint64_t *store, uint64_t *created) { (void)m; *load = *store = *created = 0; }
void eg_metal_stats(EgMetal *m, uint64_t *cbs, uint64_t *syncs, uint64_t *wait_ns, uint64_t *gpu_ns, uint64_t *passes)
{
    *cbs = m->flushes; *syncs = m->syncs; *wait_ns = m->wait_ns; *gpu_ns = 0; *passes = 0;
}
void eg_metal_snap_want(EgMetal *m, uint64_t off) { (void)m; (void)off; }
const void *eg_metal_snap_get(EgMetal *m, uint64_t *seq, uint64_t *off, uint32_t *w, uint32_t *h, uint32_t *pitch,
                              uint32_t *bpp)
{
    (void)m; *seq = 0; *off = 0; *w = *h = *pitch = *bpp = 0;
    return NULL;
}

/* Optics additions for the stub (declared in the stub's copy of the header): GPU-owned VRAM written back before the
 * CPU side touches [off, off+n) (write: GPU copies dropped), and CPU writes seen by the dirty scan. 0 = ok. */
int eg_metal_materialize(EgMetal *m, uint64_t off, uint64_t n, int write)
{
    int r;
    pthread_mutex_lock(&m->mu);
    r = r5xx_exec_materialize(m->x, off, off + n, write);
    if (eg_log() && !(off == 0x180000 && n == 0x7e9000) && eg_logged < 400000) fprintf(eg_log(), "mat %llx %llx w%d -> %d\n", (unsigned long long)off, (unsigned long long)n, write, r);
    pthread_mutex_unlock(&m->mu);
    return r;
}
int eg_metal_written_runs(EgMetal *m, const uint64_t *runs, size_t n)
{
    int r;
    pthread_mutex_lock(&m->mu);
    r = r5xx_exec_vram_written_runs(m->x, runs, n);
    if (eg_log() && eg_logged < 400000) fprintf(eg_log(), "written %llx %llx (+%zu) -> %d\n", (unsigned long long)runs[0], (unsigned long long)runs[1], n - 1, r);
    pthread_mutex_unlock(&m->mu);
    return r;
}
