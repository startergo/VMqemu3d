/*
 * Optics options table (options.h).  Values are kept as the difference from the default, so the zero-initialised
 * table holds every default with no initialisation step.  Strings are replaced, never freed: a reader on a render
 * thread may still hold the old pointer (a few bytes per qom-set).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#include "options.h"
#include "r5xx_exec.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { D = R5XX_OPT_DIAG, R = R5XX_OPT_R5XX, E = R5XX_OPT_EG };
enum { INT, STR };
enum { LIVE, INIT };
typedef struct { const char *name; unsigned char scope, type, when; long def; const char *env; } Def;

static const Def defs[OPT_COUNT] = {
    [OPT_TRACE]                 = {"trace", D, INT, LIVE, 0, "OPTICS_TRACE"},
    [OPT_REFUSE]                = {"refuse", D, INT, LIVE, 0, "OPTICS_REFUSE_LOG"},
    [OPT_STATE]                 = {"state", D, INT, LIVE, 0, "OPTICS_STATE_LOG"},
    [OPT_BLEND]                 = {"blend", D, INT, LIVE, 0, "OPTICS_BLEND_LOG"},
    [OPT_BORDER]                = {"border", D, INT, LIVE, 0, "OPTICS_BORDER_DUMP"},
    [OPT_SURFACE]               = {"surface", D, INT, LIVE, 0, "OPTICS_SURFACE_LOG"},
    [OPT_TEX]                   = {"tex", D, INT, LIVE, 0, "OPTICS_TEX_LOG"},
    [OPT_DXT]                   = {"dxt", D, INT, LIVE, 0, "OPTICS_DXT_DUMP"},
    [OPT_RATE]                  = {"rate", D, INT, LIVE, 0, "OPTICS_RATE"},
    [OPT_HITCH]                 = {"hitch", D, INT, LIVE, 0, "OPTICS_HITCH"},
    [OPT_PASSES]                = {"passes", D, INT, LIVE, 0, "OPTICS_PASS_REASONS"},
    [OPT_EVAL]                  = {"eval", D, INT, LIVE, 0, "OPTICS_EVAL_TRACE"},
    [OPT_RAW_VERTICES]          = {"raw-vertices", R, INT, INIT, 1, "OPTICS_RAW_VERTICES"},
    [OPT_RAW_STREAMS]           = {"raw-streams", R, INT, INIT, 1, "OPTICS_RAW_STREAMS"},
    [OPT_RAW_AOS]               = {"raw-aos", R, INT, INIT, 0, "OPTICS_RAW_AOS"},
    [OPT_DEPTH_EQUAL_AS_LEQUAL] = {"depth-equal-as-lequal", R, INT, INIT, 0, "OPTICS_DEPTH_EQUAL_AS_LEQUAL"},
    [OPT_EXACT_PITCH]           = {"exact-pitch", R, INT, INIT, 1, "OPTICS_EXACT_PITCH"},
    [OPT_MSAA]                  = {"msaa", R, INT, INIT, 1, "OPTICS_MSAA"},
    [OPT_BYPASS_DST]            = {"bypass-dst", R, INT, INIT, 0, "OPTICS_BYPASS_DST"},
    [OPT_VAP_NORM2]             = {"vap-norm2", R, INT, INIT, 0, "OPTICS_VAP_NORM2"},
    [OPT_YUV422]                = {"yuv422", R, INT, INIT, 1, "OPTICS_YUV422"},
    [OPT_DXT1_ALPHA]            = {"dxt1-alpha", R, INT, INIT, 1, "OPTICS_DXT1_ALPHA"},
    [OPT_MIP_LEVELS]            = {"mip-levels", R, INT, INIT, 1, "OPTICS_MIP_LEVELS"},
    [OPT_CULL]                  = {"cull", R, INT, INIT, 1, "OPTICS_CULL"},
    [OPT_DEPTH_IO]              = {"depth-io", R, INT, INIT, 1, "OPTICS_DEPTH_IO"},
    [OPT_WRITTEN_EXPORT]        = {"written-export", R, INT, INIT, 1, "OPTICS_WRITTEN_EXPORT"},
    [OPT_COMMIT_LAZY]           = {"commit-lazy", R, INT, INIT, 0, "OPTICS_COMMIT_LAZY"},
    [OPT_COMMIT_DRAWS]          = {"commit-draws", R, INT, INIT, 512, "OPTICS_COMMIT_DRAWS"},
    [OPT_FENCE_WAIT]            = {"fence-wait", R, INT, INIT, 0, "OPTICS_FENCE_WAIT"},
    [OPT_DEPTH_CAPACITY]        = {"depth-capacity", R, INT, INIT, 0, "OPTICS_DEPTH_CAPACITY"},
    [OPT_GPU_VTE]               = {"gpu-vte", R, INT, INIT, 0, "OPTICS_GPU_VTE"},
    [OPT_RENDER_OWNER]          = {"render-owner", R, INT, INIT, 0, "OPTICS_RENDER_OWNER"},
    [OPT_BIND_CACHE]            = {"bind-cache", R, INT, INIT, 1, "OPTICS_BIND_CACHE"},
    [OPT_US_SWZ7]               = {"us-swz7", R, INT, INIT, 0, "OPTICS_US_SWZ7"},
    [OPT_SURFACE_DUMP]          = {"surface-dump", R, STR, LIVE, 0, "OPTICS_SURFACE_DUMP"},
    [OPT_SURFACE_DUMP_SMALL]    = {"surface-dump-small", R, INT, LIVE, 0, "OPTICS_SURFACE_DUMP_SMALL"},
    [OPT_TEXTURE_DUMP]          = {"texture-dump", R, STR, LIVE, 0, "OPTICS_TEXTURE_DUMP"},
    [OPT_TEXTURE_DUMP_SKIP]     = {"texture-dump-skip", R, STR, LIVE, 0, "OPTICS_TEXTURE_DUMP_SKIP"},
    [OPT_SHADER_FAILURES]       = {"shader-failures", R, STR, LIVE, 0, "OPTICS_SHADER_FAILURES"},
    [OPT_DRAW_PROBE]            = {"draw-probe", R, INT, LIVE, 0, "OPTICS_DRAW_PROBE"},
    [OPT_DRAW_PROBE_EVERY]      = {"draw-probe-every", R, INT, LIVE, 7919, "OPTICS_DRAW_PROBE_EVERY"},
    [OPT_DRAW_PROBE_FORMAT]     = {"draw-probe-format", R, INT, LIVE, -1, "OPTICS_DRAW_PROBE_FORMAT"},
    [OPT_DRAW_PROBE_QUERY]      = {"draw-probe-query", R, INT, LIVE, 0, "OPTICS_DRAW_PROBE_QUERY"},
    [OPT_DRAW_PROBE_CFMT]       = {"draw-probe-cfmt", R, INT, LIVE, -1, "OPTICS_DRAW_PROBE_CFMT"},
    [OPT_DRAW_PROBE_MINVERTS]   = {"draw-probe-minverts", R, INT, LIVE, 0, "OPTICS_DRAW_PROBE_MINVERTS"},
    [OPT_DRAW_PROBE_MAXH]       = {"draw-probe-maxh", R, INT, LIVE, 0, "OPTICS_DRAW_PROBE_MAXH"},
    [OPT_PROBE_TEXDUMP]         = {"probe-texdump", R, INT, LIVE, 0, "OPTICS_PROBE_TEXDUMP"},
    [OPT_PROBE_PIXEL]           = {"probe-pixel", R, STR, LIVE, 0, "OPTICS_PROBE_PIXEL"},
    [OPT_FLAT_ALL]              = {"flat-all", R, INT, LIVE, 0, "OPTICS_FLAT_ALL"},
    [OPT_DEPTH_OFF]             = {"depth-off", R, INT, LIVE, 0, "OPTICS_DEPTH_OFF"},
    [OPT_EG_LOG]                = {"eg-log", E, STR, LIVE, 0, "EG_OPTICS_LOG"},
    [OPT_EG_EXPORT]             = {"eg-export", E, INT, LIVE, 0, "EG_OPTICS_EXPORT"},
    [OPT_EG_REFUSE]             = {"eg-refuse", E, INT, LIVE, 0, "EG_OPTICS_REFUSE"},
    [OPT_EG_CAPTURE]            = {"eg-capture", E, STR, LIVE, 0, "EG_OPTICS_CAPTURE"},
    [OPT_EG_NOCACHE]            = {"eg-nocache", E, INT, LIVE, 0, "EG_OPTICS_NOCACHE"},
};

static _Atomic long delta[OPT_COUNT];
static _Atomic(const char *) text[OPT_COUNT];
static atomic_uchar given[OPT_COUNT];
static atomic_int frozen;

long optics_opt(OpticsOpt o) { return defs[o].def + atomic_load_explicit(&delta[o], memory_order_relaxed); }
const char *optics_opt_str(OpticsOpt o)
{
    const char *s = atomic_load_explicit(&text[o], memory_order_acquire);
    return s && *s ? s : NULL;
}
int optics_opt_given(OpticsOpt o) { return atomic_load_explicit(&given[o], memory_order_relaxed); }
void optics_options_freeze(void) { atomic_store(&frozen, 1); }

static int find(const char *name, size_t n)
{
    for (int o = 0; o < OPT_COUNT; o++) {
        const char *d = defs[o].name;
        size_t i = 0;
        while (i < n && d[i] && (name[i] == '_' ? '-' : name[i]) == d[i]) i++;
        if (i == n && !d[i]) return o;
    }
    return -1;
}

static void unquote(char **w)
{
    size_t len = strlen(*w);
    if (len >= 2 && (**w == '"' || **w == '\'') && (*w)[len - 1] == **w) { (*w)[len - 1] = 0; ++*w; }   /* HMP */
}

/* "name=value,…"; a comma-separated piece without '=' continues the previous value (probe-pixel=x,y).  All items
 * are checked before any is applied: on error nothing changes. */
int r5xx_optics_set(const char *spec, unsigned scope, char *err, size_t err_len)
{
    enum { MAX = 64 };
    struct { int o; long v; char *s; } it[MAX];
    unsigned n = 0;
    char *copy = strdup(spec ? spec : ""), *w = copy, *save = NULL;
    int rc = -1;
    if (!copy) { snprintf(err, err_len, "out of memory"); return -1; }
    unquote(&w);
    for (char *p = strtok_r(w, ",", &save); p; p = strtok_r(NULL, ",", &save)) {
        while (*p == ' ') p++;
        unquote(&p);
        char *eq = strchr(p, '=');
        if (!eq) {
            if (!*p) continue;
            if (!n || defs[it[n - 1].o].type != STR) { snprintf(err, err_len, "'%s': expected name=value", p); goto out; }
            size_t a = strlen(it[n - 1].s), b = strlen(p);
            char *s = realloc(it[n - 1].s, a + b + 2);
            if (!s) { snprintf(err, err_len, "out of memory"); goto out; }
            s[a] = ','; memcpy(s + a + 1, p, b + 1); it[n - 1].s = s;
            continue;
        }
        int o = find(p, (size_t)(eq - p));
        if (o < 0 || !(defs[o].scope & scope)) {
            snprintf(err, err_len, "unknown option '%.*s' (qom-get lists them)", (int)(eq - p), p); goto out;
        }
        if (n == MAX) { snprintf(err, err_len, "more than %d options", MAX); goto out; }
        it[n].o = o; it[n].v = 0; it[n].s = NULL;
        if (defs[o].type == STR) {
            if (!(it[n].s = strdup(eq + 1))) { snprintf(err, err_len, "out of memory"); goto out; }
        } else {
            char *e; it[n].v = strtol(eq + 1, &e, 0);
            if (!eq[1] || *e) { snprintf(err, err_len, "%s: '%s' is not an integer", defs[o].name, eq + 1); goto out; }
            if (defs[o].when == INIT && atomic_load(&frozen) && it[n].v != optics_opt(o)) {
                snprintf(err, err_len, "%s is fixed once the 3D executor exists (set it on the command line)",
                         defs[o].name);
                goto out;
            }
        }
        n++;
    }
    for (unsigned i = 0; i < n; i++) {
        int o = it[i].o;
        if (defs[o].type == STR) { atomic_store_explicit(&text[o], it[i].s, memory_order_release); it[i].s = NULL; }
        else atomic_store_explicit(&delta[o], it[i].v - defs[o].def, memory_order_relaxed);
        atomic_store_explicit(&given[o], 1, memory_order_relaxed);
    }
    rc = 0;
out:
    if (rc) for (unsigned i = 0; i < n; i++) free(it[i].s);
    free(copy);
    return rc;
}

size_t r5xx_optics_get(unsigned scope, char *buf, size_t len)
{
    size_t at = 0;
    for (int o = 0; o < OPT_COUNT; o++) {
        if (!(defs[o].scope & scope)) continue;
        const char *s = atomic_load_explicit(&text[o], memory_order_acquire);
        int k = defs[o].type == STR ? snprintf(buf ? buf + (at < len ? at : len) : NULL, at < len ? len - at : 0,
                                               "%s%s=%s", at ? "," : "", defs[o].name, s ? s : "")
                                    : snprintf(buf ? buf + (at < len ? at : len) : NULL, at < len ? len - at : 0,
                                               "%s%s=%ld", at ? "," : "", defs[o].name, optics_opt(o));
        at += k > 0 ? (size_t)k : 0;
    }
    if (buf && len && at >= len) buf[len - 1] = 0;
    return at;
}

const char *r5xx_optics_env_name(const char *name)
{
    int o = name ? find(name, strlen(name)) : -1;
    return o < 0 ? NULL : defs[o].env;
}
