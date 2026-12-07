# Provenance

Files in this directory are copied from Ptolemy (https://github.com/dadanobel/ptolemy), `src/optics`, at commit
`fd196a0`, licensed GPL-2.0-or-later (`LICENSE` in that repository; SPDX headers kept in every file).

Changes for the R5xx (R500) as used by Apple's ATIRadeonX1000 driver are marked in the code with `R500:` comments
and listed here:

| Change | File | Evidence |
|---|---|---|
| SC_SCISSORS without the 1440 offset (`SCISSOR_OFFSET` 0) | `draw.c` | Mesa `r300_emit.c` R500 branch: TL 0, BR `(w-1)\|(h-1)<<13`; captured BR values decode to in-screen rectangles only without the offset |
| PVS inputs 0-31 (`OPTICS_DRAW_INPUTS` 32) | `draw.h`, `draw.c` | compositor stream `VAP_PROG_STREAM_CNTL_0` upper half 0x9604: DST_VEC_LOC 22; Mesa `radeon_code.h` VSF_MAX_INPUTS 32; shader IR already allows 32 |
| PVS memory map: code 0-1023, constants from 1024, user clip planes from 1536; memory 2048 vectors | `r300_state.c`, `draw.c` | Mesa `r300_reg.h` R500_PVS_CONST_START 1024, R500_PVS_UCP_START 1536; `radeon_code.h` R500_VS_MAX_ALU 1024; GL capture PVS_CODE_CNTL_0 0x3ffffbfe (slots 1022-1023), uploads at 0x400/0x480/0x606 |
| Known limit: one PVS program up to 256 instructions (`PT_R2_SHADER_WORDS` 1026) | `r300_state.c` | captured programs are 2-16 instructions |
| PVS decoder accepts instruction slots up to 1023 | `foundation/shader_decode.c` | as above (GL capture program at slots 1022-1023) |
| Colour pitch masked with 0x3ffe by default (`OPTICS_EXACT_PITCH` default on) | `draw.c` | Mesa `r300_reg.h` R300_COLORPITCH_MASK 0x3FFE; GL capture mip targets RB3D_COLORPITCH0 0x00c20004 (pitch 4) |
| Fragment program memory: GA_US_VECTOR_INDEX/DATA, 512 x 6-word instructions, 256 x 4-word constants; program = R5US header + US_CODE_ADDR range | `r300_state.c`, `r300_state.h` | Mesa `r300_fs.c` R500 emit (INDEX TYPE_INSTR then inst0-5 per instruction), `r300_emit.c` r500_emit_fs_constants (TYPE_CONST, 4 floats) |
| R500 fragment decode, TEX instructions only (unit, op, src, dst; texture mask) | `foundation/shader_decode.c` | Mesa `r300_reg.h` R500_INST_TYPE_TEX, R500_TEX_ID, R500_TEX_INST_*, R500_TEX_SRC/DST_ADDR; `r500_fragprog_emit.c` emit_tex |
| RS: R500_RS_IP (0x4074, SEL_S/T/R/Q absolute 6-bit, 62/63 = 0/1, COL_PTR 26:24, COL_FMT 30:27) and R500_RS_INST (0x4320, TEX 3:0/4/11:5, COL 15:12/17:16/24:18) | `draw.c` | Mesa `r300_reg.h` R500_RS_*, `r300_state_derived.c` r500_rs_* |
| Fragment constants: fp32 from GA_US_VECTOR constant memory (first 32) | `draw.c` | Mesa `r300_emit.c` r500_emit_fs_constants |
| R500 fragment ALU/OUT decode into the shared IR (RGB/alpha/RGBA words, swizzles, modifiers, omod, clamps, output and write masks); refused: flow control, predication, relative addressing, MDH/MDV, SIN/COS, temporaries 32 and up, non-identity TEX destination swizzle | `foundation/shader_decode.c` | Mesa `r300_reg.h` R500_INST_*, R500_RGB_*, R500_ALPHA_*, R500_ALU_RGBA_*; `r500_fragprog.c` r500FragmentProgramDump field layout |
| R500 inline constants (source address bit 7, const bit clear): `PT_R2_INLINE`, value 2^(((idx>>3)&15)-7) * (1+(idx&7)/8) | `foundation/shader_ir.h`, `shader_decode.c`, `shader_eval.c`, `shader_msl.c` | Mesa `radeon_compiler_util.c` rc_inline_to_float, `r500_fragprog_emit.c` use_source; captured source index 0x88 |
| R500 swizzle code HALF (5) as IR swizzle 7 = 0.5 | `foundation/shader_decode.c`, `shader_eval.c`, `shader_msl.c` | Mesa `r300_reg.h` R500_SWIZZLE_HALF |
| R500 TEX write mask (inst0 14:11) and source coordinate swizzle (inst2 15:8); destination swizzle must be identity (0xe4) | `foundation/shader_ir.h`, `shader_decode.c`, `shader_eval.c`, `shader_msl.c` | Mesa `r300_reg.h` R500_TEX_SRC_S/T/R/Q_SWIZ_*, R500_TEX_DST_*_SWIZ_*; captured inst2 0xe4000c00 (`.xw` coordinate) |
| MSL test kernel (`pt_r2_shader_msl`) honours the TEX write mask as the fragment body and the interpreter do | `foundation/shader_msl.c` | `tools/r5xx-shadercheck`: US program 1 of capture 1 differs (o0.z Metal 0.25, interpreter 0.5) without it |

## P4: Metal executor

Copied from the same commit: `renderer.mm`, `renderer.h`, `frontend_metal.mm`, `diagnostics_metal.mm/.h`,
`render_owner.h`, `io.c/.h`, `timeline.c/.h`, `address.c/.h`, `diagnostics.c/.h`, `diagnostics_io.c`, `executor.h`,
`foundation/msaa.c/.h`, `foundation/resolve.c/.h`, `foundation/surface_metal.m/.h`; also `pixel.c/.h`,
`raw_vertex.h`, `shader_failure.h`, `foundation/pm4.c/.h`, `foundation/primitive.c/.h`, `foundation/shader_fp.h`.
Unchanged today (byte-identical to fd196a0): `io.c/.h`, `timeline.c/.h`, `address.c/.h`, `diagnostics.c/.h`,
`diagnostics_io.c`, `diagnostics_metal.mm/.h`, `foundation/msaa.c/.h`, `foundation/resolve.c/.h`, `pixel.c/.h`,
`raw_vertex.h`, `foundation/pm4.c/.h`, `foundation/primitive.c/.h`, `foundation/shader_fp.h`. The others are changed:
the table below and "Later changes".
New (this repository): `r5xx_exec.c/.h` (the frontend services `executor.h` declares, for the QEMU stub; see its
header comment).

| Change | File | Evidence |
|---|---|---|
| Colour import materializes whole 4 KiB pages, not only the surface's bytes | `frontend_metal.mm` | VRAM ownership in `io.c` is per 4 KiB page; GL capture mip targets 0x2b000/0x2b400/0x2b500/0x2b560 share one page; without it 4 IMMD_2 draws failed with "VRAM watch 0x2b560+16: busy" (`tools/r5xx-exec-smoke`) |
| `f24` marked unused (fragment constants are fp32 on R500) | `draw.c` | `-Werror` build of `r5xx/build-lib.sh` |

## Later changes (status 2026-12-06)

Measured by diffing each file against Ptolemy fd196a0. Besides the R500 changes above:

| Change | Files |
|---|---|
| External programs for the Evergreen device (`ati-evergreen-stub`, the `-Deg_optics=true` build): `drawExternal` with its own MSL source, pipelines, samplers and depth state; native-format colour targets and textures (imported and exported as raw bytes) | `renderer.mm`, `renderer.h`, `executor.h` (`draw_eg` and the Evergreen depth entry), `frontend_metal.mm`, `foundation/surface_metal.m/.h` (`surfaceWithDevice:...pixelFormat:`) |
| One options table instead of `getenv` (`optics_opt` / `optics_opt_str`) | `render_owner.h`, `shader_failure.h`, `frontend_metal.mm`, `options.c/.h` |
| Texture copies keep a version so a CPU write after the copy re-imports it; dirty-scan runs (`written_runs`) drop cached GPU copies over the range | `frontend_metal.mm` |
| Development instruments (surface dumps, write-back timing, the surface probe), off by default | `frontend_metal.mm` |
| R500 fragment constants 256 (`us_constant[256][4]`); raw-vertex attribute arrays sized by `OPTICS_DRAW_INPUTS` | `draw.h` |
| Interpreter changes for the shared IR (as in the table above) | `foundation/shader_eval.c` |

New (this repository): `eg_exec.c` and `frontend_eg.inc` (the Evergreen executor API on Optics), `eg/` (snapshots of
the Evergreen device's headers from 2026-11-09; they differ from today's `hw/display/ati-evergreen-metal.h` and
`ati-evergreen-shader.h`), `options.c/.h`.

