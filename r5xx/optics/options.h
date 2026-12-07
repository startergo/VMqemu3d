/*
 * Optics options: the one table of switches, dump paths and probe parameters that were OPTICS_* / EG_OPTICS_*
 * environment variables until 2026-11-13.  Set through the devices' QOM properties (r5xx_exec.h:
 * r5xx_optics_set / r5xx_optics_get); every site reads its value with one relaxed atomic load.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef OPTICS_OPTIONS_H
#define OPTICS_OPTIONS_H
#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    /* diag scope (ati-r5xx-stub "diag" categories): log switches, 0 or 1 */
    OPT_TRACE, OPT_REFUSE, OPT_STATE, OPT_BLEND, OPT_BORDER, OPT_SURFACE, OPT_TEX, OPT_DXT, OPT_RATE, OPT_HITCH,
    OPT_PASSES, OPT_EVAL,
    /* r5xx scope, fixed once an executor exists (read once before) */
    OPT_RAW_VERTICES, OPT_RAW_STREAMS, OPT_RAW_AOS, OPT_DEPTH_EQUAL_AS_LEQUAL, OPT_EXACT_PITCH, OPT_MSAA,
    OPT_BYPASS_DST, OPT_VAP_NORM2, OPT_YUV422, OPT_DXT1_ALPHA, OPT_MIP_LEVELS, OPT_CULL, OPT_DEPTH_IO,
    OPT_WRITTEN_EXPORT, OPT_COMMIT_LAZY, OPT_COMMIT_DRAWS, OPT_FENCE_WAIT, OPT_DEPTH_CAPACITY, OPT_GPU_VTE,
    OPT_RENDER_OWNER, OPT_BIND_CACHE, OPT_US_SWZ7,
    /* r5xx scope, live: dumps, probes, development hacks */
    OPT_SURFACE_DUMP, OPT_SURFACE_DUMP_SMALL, OPT_TEXTURE_DUMP, OPT_TEXTURE_DUMP_SKIP, OPT_SHADER_FAILURES,
    OPT_DRAW_PROBE, OPT_DRAW_PROBE_EVERY, OPT_DRAW_PROBE_FORMAT, OPT_DRAW_PROBE_QUERY, OPT_DRAW_PROBE_CFMT,
    OPT_DRAW_PROBE_MINVERTS, OPT_DRAW_PROBE_MAXH, OPT_PROBE_TEXDUMP, OPT_PROBE_PIXEL, OPT_FLAT_ALL, OPT_DEPTH_OFF,
    /* eg scope (ati-evergreen-stub "optics", CONFIG_EG_OPTICS) */
    OPT_EG_LOG, OPT_EG_EXPORT, OPT_EG_REFUSE, OPT_EG_CAPTURE, OPT_EG_NOCACHE,
    OPT_COUNT
} OpticsOpt;

long optics_opt(OpticsOpt o);               /* integer value (strings: 0) */
const char *optics_opt_str(OpticsOpt o);    /* string value, NULL when empty */
int optics_opt_given(OpticsOpt o);          /* set explicitly at least once (the old "variable present" tests) */
void optics_options_freeze(void);           /* r5xx_exec_create: creation-time options are fixed from here on */

#ifdef __cplusplus
}
#endif
#endif
