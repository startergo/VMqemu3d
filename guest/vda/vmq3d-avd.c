/*
 * vmq3d-avd: VMqemu3d's H.264 decoder plugin for AppleGVA on OS X 10.9 (VideoDecodeAcceleration / VideoToolbox).
 *
 * Installed in place of /System/Library/Extensions/AMDRadeonVADriver.bundle/Contents/MacOS/AMDRadeonVADriver, with
 * Apple's binary kept beside it as AMDRadeonVADriver.real (the guest's own copy; nothing of Apple's ships with
 * VMqemu3d).  Apple's plugin refuses the emulated HD 5870 (Evergreen is generation 1 in its table) and its UVD path
 * hangs the emulated GPU, so the decode itself is done here: each access unit goes to the host through pt-agent's
 * PTA_VDFRAME (CPUID), the host decodes it with VideoToolbox and writes the picture into the command's IOSurface.
 * Apple's plugin still does the bookkeeping that needs no UVD (capabilities, driver creation, bitstream and pixel
 * pools, driver parameters); this plugin answers context creation and everything that would reach a UVD context.
 *
 * Internal layouts used (AMDRadeonVADriver / AppleGVA of 10.9.5, read from their disassembly):
 *   AVD_DriverContextInit +0 -> { u32 n; AVD_FunctionInfo **fn (+8); void **ctx_out (+0x10) }; +8 <- capability
 *     list (*(driver + 0x10) + 8)                       AvdVAInterface::CreateContexts
 *   AVD_FunctionInfo +0x20 / +0x24 width / height
 *   AVD_CmdList { u32 n; AVD_CmdInfo **cmd (+8) }; AVD_CmdInfo +0 type (1 decode), +0x20 picture record,
 *     +0x30 -> +0x20 -> +0x10 output IOSurface          ScheduleCommandList, DecodePicture
 *   picture record +0x270 pool id, +0x274 buffer index, +0x278 slice count, +0x290 -> { u32 size; u32 offset }*
 *                                                       AvdAvcDataProcessor::SetBitstreamFields
 *   driver +0x24 + k * 0x110: pool slot k (u32 id); its textures at +0x30 + i * 8; texture +0x80 CPU base
 *   AppleGVA's AVFQTX instance (CreateDriver argument +0x18): +0x44 / +0x48 SPS / PPS counts, SPS at +0x4c,
 *     PPS at +0x204c
 * Every one is checked (readable, plausible) before use; when a check fails, or the host has no decoder, context
 * creation is refused and the application decodes in software.  Nothing that needs UVD is ever forwarded.
 *
 * Environment: VMQ3D_AVD_LOG=1 logs to /tmp/vmq3d-avd.log, or through pt-agent's PTA_LOG (tag avd) in a sandboxed
 * application; VMQ3D_AVD_NOHOST=1 behaves as if the host had no decoder (test of the software fallback).
 * Build (10.9 guest): clang -bundle -arch x86_64 -O2 -o AMDRadeonVADriver vmq3d-avd.c
 *   -framework IOSurface -framework CoreFoundation
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurface.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../agent/pt-agent-abi.h"

#define REAL "/System/Library/Extensions/AMDRadeonVADriver.bundle/Contents/MacOS/AMDRadeonVADriver.real"
#define NFN 16
#define NDRV 16
#define CTX_MAGIC 0x41564450u

enum { F_CREATE_DRIVER, F_DELETE_DRIVER, F_CREATE_CONTEXTS, F_DELETE_CONTEXTS, F_GET_BITSTREAM_INFO,
       F_ALLOC_BITSTREAM_POOL, F_FREE_BITSTREAM_POOL, F_GET_PIXEL_INFO, F_ALLOC_PIXEL_POOL, F_FREE_PIXEL_POOL,
       F_SCHEDULE, F_QUERY, F_SET_CONTEXT_PARAM, F_GET_CONTEXT_PARAM, F_SET_DRIVER_PARAM, F_GET_DRIVER_PARAM };

typedef long (*fn_t)(void *, void *, void *);
struct avd_table { void *priv; fn_t fn[NFN]; };

struct ctx { uint32_t magic, index; };

struct drv {                    /* one per driver (VDA decoder) */
    uintptr_t handle;           /* the driver handle Apple's CreateDriver returned (every later call's first arg) */
    uint8_t *avfqtx;            /* AppleGVA's AVFQTX instance */
    uint32_t sess;              /* the host session, 0: none */
    uint32_t frames, failed;
};

static void *real;
static struct avd_table *rt;    /* one of the real plugin's tables: its entry points are the same in every table */
static struct { struct avd_table *ours, *theirs; } tabs[NDRV];
static struct drv drvs[NDRV];
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static FILE *lg;
static int logging, host_ok = -1;

static int pta(uint32_t op, uint32_t id, const void *ptr, uint64_t a1, uint64_t a2, uint32_t r[3])
{
    uint32_t eax = PTA_MAGIC, ebx, ecx = op;
    uint64_t rdx = (uint64_t)(uintptr_t)ptr;
    register uint64_t r8 __asm__("r8") = a1;
    register uint64_t r9 __asm__("r9") = a2;
    __asm__ volatile("cpuid" : "+a"(eax), "=b"(ebx), "+c"(ecx), "+d"(rdx)
                     : "D"((uint64_t)0), "S"((uint64_t)id), "r"(r8), "r"(r9) : "memory");
    r[0] = ebx; r[1] = ecx; r[2] = (uint32_t)rdx;
    return (int)eax;
}

/* a log line: with VMQ3D_AVD_LOG, or `always` (refusals, failures) when the host has pt-agent */
static void L(int always, const char *f, ...)
{
    char b[1024];
    if (!logging && !always) return;
    va_list a; va_start(a, f); int n = vsnprintf(b + 3, sizeof b - 3, f, a); va_end(a);
    if (n < 0) return;
    if (n > (int)sizeof b - 4) n = sizeof b - 4;
    if (lg) { fputs(b + 3, lg); fflush(lg); return; }
    if (host_ok != 1) return;
    uint32_t r[3];
    memcpy(b, "avd", 3);
    pta(PTA_LOG, 0, b, (uint64_t)n + 3, 3, r);
}

static int readable(uintptr_t p, size_t n, void *dst)
{
    vm_size_t got = 0;
    if (p < 0x100000) return 0;
    return vm_read_overwrite(mach_task_self(), p, n, (vm_address_t)dst, &got) == KERN_SUCCESS && got == n;
}

static int rdptr(uintptr_t p, uintptr_t *v) { return readable(p, 8, v); }

/* PTA_LOG answers EBX PTA_MAGIC only on a host with pt-agent (otherwise the CPUID leaf is an ordinary one) */
static int host_present(void)
{
    if (host_ok < 0) {
        uint32_t r[3] = {0};
        static const char t[] = "avdvmq3d-avd loaded";
        host_ok = pta(PTA_LOG, 0, t, sizeof t - 1, 3, r) == PTA_OK && r[0] == PTA_MAGIC;
    }
    return host_ok;
}

static struct drv *drv_of(uintptr_t handle, int make)
{
    struct drv *d = NULL;
    if (!handle) return NULL;
    pthread_mutex_lock(&mu);
    for (int i = 0; i < NDRV && !d; i++)
        if (drvs[i].handle == handle) d = &drvs[i];
    for (int i = 0; i < NDRV && !d && make; i++)
        if (!drvs[i].handle) { d = &drvs[i]; memset(d, 0, sizeof *d); d->handle = handle; }
    pthread_mutex_unlock(&mu);
    return d;
}

static size_t trimmed(const uint8_t *p, size_t max)
{
    while (max && !p[max - 1]) max--;
    return max;
}

/* the host session for this driver's stream; 0 on any doubt */
static int vd_open(struct drv *d, uint32_t w, uint32_t h)
{
    static struct pta_vdopen o;         /* static: its address goes through CPUID; filled under mu */
    uint32_t r[3] = {0}, ns = 0, np = 0;
    uint8_t s0 = 0, p0 = 0;
    int ok = 0;
    uintptr_t q = (uintptr_t)d->avfqtx;
    if (!q || !readable(q + 0x44, 4, &ns) || !readable(q + 0x48, 4, &np) || !readable(q + 0x4c, 1, &s0) ||
        !readable(q + 0x204c, 1, &p0) || ns != 1 || np != 1 || (s0 & 0x1f) != 7 || (p0 & 0x1f) != 8 || !w || !h ||
        w > PTA_VD_DIM_MAX || h > PTA_VD_DIM_MAX) {
        L(1, "no host decoder: parameter sets not found (sps %u pps %u)\n", ns, np);
        return 0;
    }
    pthread_mutex_lock(&mu);
    memset(&o, 0, sizeof o);
    o.width = w; o.height = h;
    if (readable(q + 0x4c, PTA_VD_PS_MAX, o.sps) && readable(q + 0x204c, PTA_VD_PS_MAX, o.pps)) {
        o.sps_len = (uint32_t)trimmed(o.sps, PTA_VD_PS_MAX);
        o.pps_len = (uint32_t)trimmed(o.pps, PTA_VD_PS_MAX);
        if (o.sps_len && o.pps_len && o.sps_len < PTA_VD_PS_MAX && o.pps_len < PTA_VD_PS_MAX &&
            pta(PTA_VDOPEN, 0, &o, 0, 0, r) == PTA_OK) {
            d->sess = r[0];
            ok = 1;
        }
    }
    pthread_mutex_unlock(&mu);
    L(!ok, "host decoder %ux%u sps %u pps %u: %s (session %u, host status %d)\n", w, h, o.sps_len, o.pps_len,
      ok ? "open" : "refused", r[0], (int)r[1]);
    return ok;
}

static void vd_close(struct drv *d)
{
    if (d && d->sess) {
        uint32_t r[3];
        L(0, "host session %u closed after %u frames (%u failed)\n", d->sess, d->frames, d->failed);
        pta(PTA_VDCLOSE, d->sess, NULL, 0, 0, r);
        d->sess = 0;
    }
}

/* CreateContexts: one context per function info, the capability list pointer as Apple's stores it, and a host
 * session; refused (5, no contexts) when the host cannot decode, so AppleGVA falls back to software */
static long own_create(uintptr_t a, uintptr_t b)
{
    uintptr_t p = 0, fn = 0, outp = 0, caps = 0, fi = 0;
    uint32_t n = 0, w = 0, h = 0;
    struct drv *d = drv_of(a, 0);
    if (!b || !d || !rdptr(b, &p) || !p || !readable(p, 4, &n) || !n || n > 8 || !rdptr(p + 8, &fn) ||
        !rdptr(p + 0x10, &outp) || !outp || !rdptr(a + 0x10, &caps) || !caps)
        return 5;
    for (uint32_t i = 0; i < n; i++) ((void **)outp)[i] = NULL;
    if (!host_present() || getenv("VMQ3D_AVD_NOHOST")) {
        L(1, "no host decoder (pt-agent absent or VMQ3D_AVD_NOHOST): software decoding\n");
        return 5;
    }
    if (!fn || !rdptr(fn, &fi) || !readable(fi + 0x20, 4, &w) || !readable(fi + 0x24, 4, &h) || !vd_open(d, w, h))
        return 5;
    for (uint32_t i = 0; i < n; i++) {
        struct ctx *c = calloc(1, sizeof *c);
        c->magic = CTX_MAGIC; c->index = i;
        ((void **)outp)[i] = c;
    }
    *(uintptr_t *)(b + 8) = caps + 8;
    L(0, "contexts %u for %ux%u\n", n, w, h);
    return 0;
}

static long own_delete(uintptr_t a, uintptr_t b)
{
    uint32_t n = 0; uintptr_t arr = 0;
    vd_close(drv_of(a, 0));
    if (b && readable(b, 4, &n) && n <= 8 && rdptr(b + 8, &arr) && arr)
        for (uint32_t i = 0; i < n; i++) {
            uintptr_t c = 0; uint32_t m = 0;
            if (rdptr(arr + 8 * i, &c) && c && readable(c, 4, &m) && m == CTX_MAGIC) free((void *)c);
        }
    return 0;
}

/* the access unit of a decode command: the slice run in Apple's bitstream texture */
static const uint8_t *au_of(uintptr_t a, uintptr_t cmd, uint32_t *len)
{
    uintptr_t pic = 0, tab = 0, tex = 0, base = 0;
    uint32_t n = 0, total = 0, off0 = 0, pid = 0, idx = 0;
    int slot = -1;
    uint8_t chk[4];
    *len = 0;
    if (!rdptr(cmd + 0x20, &pic) || !readable(pic + 0x278, 4, &n) || !n || n > 256 || !rdptr(pic + 0x290, &tab) ||
        !readable(pic + 0x270, 4, &pid) || !readable(pic + 0x274, 4, &idx) || idx > 15)
        return NULL;
    for (int k = 0; k < 3 && slot < 0; k++) {
        uint32_t id = 0;
        if (readable(a + 0x24 + 0x110 * k, 4, &id) && id == pid) slot = k;
    }
    if (slot < 0 || !rdptr(a + 0x110 * slot + 0x30 + 8 * idx, &tex) || !tex || !rdptr(tex + 0x80, &base) || !base)
        return NULL;
    for (uint32_t i = 0; i < n; i++) {
        uintptr_t e = 0; uint32_t sz = 0, off = 0;
        if (!rdptr(tab + 8 * i, &e) || !readable(e, 4, &sz) || !readable(e + 4, 4, &off)) return NULL;
        if (i == 0) off0 = off;
        else if (off != off0 + total) return NULL;
        total += sz;
    }
    if (!total || total > PTA_VD_DATA_MAX || !readable(base + off0, 4, chk) ||
        !readable(base + off0 + total - 4, 4, chk))
        return NULL;
    *len = total;
    return (const uint8_t *)(base + off0);
}

static long own_schedule(uintptr_t a, uintptr_t list)
{
    uint32_t n = 0; uintptr_t arr = 0;
    struct drv *d = drv_of(a, 0);
    if (!list || !readable(list, 4, &n) || n > 64 || !rdptr(list + 8, &arr)) return 0;
    for (uint32_t i = 0; i < n; i++) {
        uintptr_t cmd = 0, x = 0, y = 0, surf = 0;
        uint32_t type = 0, len = 0, r[3] = {0};
        if (!rdptr(arr + 8 * i, &cmd) || !readable(cmd, 4, &type) || type != 1) continue;
        if (!d || !d->sess || !rdptr(cmd + 0x30, &x) || !rdptr(x + 0x20, &y) || !rdptr(y + 0x10, &surf) || !surf) {
            if (d) d->failed++;
            continue;
        }
        IOSurfaceRef s = (IOSurfaceRef)surf;
        const uint8_t *data = au_of(a, cmd, &len);
        int rc = -1;
        if (data && IOSurfaceGetPlaneCount(s) == 2 && !IOSurfaceLock(s, 0, NULL)) {
            static struct pta_vdframe f;    /* its address goes through CPUID; filled under mu */
            pthread_mutex_lock(&mu);
            memset(&f, 0, sizeof f);
            f.data = (uintptr_t)data; f.data_len = len;
            f.luma = (uintptr_t)IOSurfaceGetBaseAddressOfPlane(s, 0);
            f.chroma = (uintptr_t)IOSurfaceGetBaseAddressOfPlane(s, 1);
            f.luma_pitch = (uint32_t)IOSurfaceGetBytesPerRowOfPlane(s, 0);
            f.chroma_pitch = (uint32_t)IOSurfaceGetBytesPerRowOfPlane(s, 1);
            f.width = (uint32_t)IOSurfaceGetWidthOfPlane(s, 0);
            f.height = (uint32_t)IOSurfaceGetHeightOfPlane(s, 0);
            rc = pta(PTA_VDFRAME, d->sess, &f, 0, 0, r);
            pthread_mutex_unlock(&mu);
            IOSurfaceUnlock(s, 0, NULL);
        }
        d->frames++;
        if (rc != PTA_OK || !r[1]) {
            d->failed++;
            L(d->failed <= 8, "frame %u: %s (rc %d, host status %d)\n", d->frames - 1,
              data ? "not decoded" : "no access unit", rc, (int)r[0]);
        }
    }
    return 0;
}

static long call(int i, void *a, void *b, void *c)
{
    long r;
    switch (i) {
    case F_CREATE_CONTEXTS: r = own_create((uintptr_t)a, (uintptr_t)b); break;
    case F_DELETE_CONTEXTS: r = own_delete((uintptr_t)a, (uintptr_t)b); break;
    case F_SCHEDULE: r = own_schedule((uintptr_t)a, (uintptr_t)b); break;
    case F_QUERY: case F_SET_CONTEXT_PARAM: case F_GET_CONTEXT_PARAM: r = 0; break;
    default:
        if (i == F_DELETE_DRIVER) {
            struct drv *d = drv_of((uintptr_t)a, 0);
            if (d) { vd_close(d); d->handle = 0; }
        }
        r = rt->fn[i](a, b, c);
        if (i == F_CREATE_DRIVER && r == 0 && a && b) {     /* *a: the driver handle; b + 0x18: AVFQTX instance */
            uintptr_t h = 0, v = 0;
            struct drv *d;
            if (rdptr((uintptr_t)a, &h) && (d = drv_of(h, 1)) && rdptr((uintptr_t)b + 0x18, &v))
                d->avfqtx = (uint8_t *)v;
        }
    }
    if (i != F_SCHEDULE && i != F_QUERY) L(0, "call %d -> %ld\n", i, r);
    return r;
}

#define W(i) static long w##i(void *a, void *b, void *c) { return call(i, a, b, c); }
W(0) W(1) W(2) W(3) W(4) W(5) W(6) W(7) W(8) W(9) W(10) W(11) W(12) W(13) W(14) W(15)
static const fn_t wrap[NFN] = {w0, w1, w2, w3, w4, w5, w6, w7, w8, w9, w10, w11, w12, w13, w14, w15};

static void setup(void)
{
    if (real) return;
    const char *e = getenv("VMQ3D_AVD_LOG");
    logging = e && strcmp(e, "0");
    if (logging) lg = fopen("/tmp/vmq3d-avd.log", "a");
    host_present();
    L(0, "vmq3d-avd in pid %d, host %d\n", getpid(), host_ok);
    real = dlopen(REAL, RTLD_NOW | RTLD_LOCAL);
    if (!real) L(1, "no %s: %s\n", REAL, dlerror());
}

long AVD_CreateAVDAccelerator(void **out, void *in, void *info)
{
    setup();
    long (*f)(void **, void *, void *) =
        real ? (long (*)(void **, void *, void *))dlsym(real, "AVD_CreateAVDAccelerator") : 0;
    if (!f) return 5;
    long r = f(out, in, info);
    if (r == 0 && out && *out) {
        struct avd_table *t = *out, *o = calloc(1, sizeof *o);
        int kept = 0;
        rt = t;
        o->priv = t->priv;
        memcpy(o->fn, wrap, sizeof wrap);
        pthread_mutex_lock(&mu);
        for (int i = 0; i < NDRV && !kept; i++)
            if (!tabs[i].ours) { tabs[i].ours = o; tabs[i].theirs = t; kept = 1; }
        pthread_mutex_unlock(&mu);
        if (kept) *out = o;
        else free(o);                   /* no room to map it back: hand AppleGVA Apple's table... */
        if (!kept) { *out = NULL; return 5; }   /* ...would reach UVD, so refuse instead */
    }
    return r;
}

long AVD_DestroyAVDAccelerator(void *t)
{
    long (*f)(void *) = real ? (long (*)(void *))dlsym(real, "AVD_DestroyAVDAccelerator") : 0;
    void *theirs = NULL;
    pthread_mutex_lock(&mu);
    for (int i = 0; i < NDRV; i++)
        if (tabs[i].ours == t) {
            theirs = tabs[i].theirs;
            free(tabs[i].ours);
            tabs[i].ours = tabs[i].theirs = NULL;
            break;
        }
    pthread_mutex_unlock(&mu);
    return f && theirs ? f(theirs) : 0;
}

__attribute__((destructor)) static void vmq3d_avd_exit(void)
{
    for (int i = 0; i < NDRV; i++)
        if (drvs[i].handle) vd_close(&drvs[i]);
}
