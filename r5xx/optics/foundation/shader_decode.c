/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Encodings: AMD R3xx 3D Register Reference, US section; AMD R5xx
 * Acceleration 1.5, section 7.5 (R300 straight-line PVS subset). */
#include "options.h"
#include "shader_ir.h"
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#define IR_TAG 0x52325331u
static PtR2ShaderStatus fail(PtR2ShaderError *e, PtR2ShaderStatus s,
    const uint32_t *w, size_t n, size_t at, const char *why)
{
    if (e) {
        memset(e, 0, sizeof(*e)); e->status = s; e->word = (uint32_t)at;
        for (size_t k = 0; k < 4 && at < n && k < n - at; ++k)
            e->raw[e->raw_count++] = w[at + k];
        snprintf(e->reason, sizeof(e->reason), "%s", why);
    }
    return s;
}
static PtR2ShaderOperand ref(unsigned type, unsigned bank, unsigned index)
{
    PtR2ShaderOperand r = {0};
    r.type = (uint8_t)type; r.bank = (uint8_t)bank; r.index = (uint8_t)index;
    for (unsigned k = 0; k < 4; ++k) r.swizzle[k] = (uint8_t)k;
    return r;
}
static PtR2ShaderOperand us_select(unsigned sel, unsigned mod, bool rgb)
{
    PtR2ShaderOperand r = ref(rgb ? PT_R2_F32X3 : PT_R2_F32, PT_R2_ZERO, 0);
    unsigned comp = 0;
    if (rgb) {
        if (sel < 12) { r.bank = PT_R2_CS; r.index = sel / 4; comp = sel % 4; }
        else if (sel < 15) { r.bank = PT_R2_AS; r.index = sel - 12; comp = 4; }
        else if (sel < 19) { r.bank = PT_R2_PRESUB_RGB; comp = sel - 15; }
        else if (sel == 19) { r.bank = PT_R2_PRESUB_ALPHA; comp = 4; }
        else if (sel <= 22) r.bank = (uint8_t)(PT_R2_ZERO + sel - 20);
        else if (sel < 29) {
            r.bank = PT_R2_CS; r.index = (sel - 23) % 3;
            for (unsigned k = 0; k < 3; ++k) r.swizzle[k] = (uint8_t)((k + (sel < 26 ? 1 : 2)) % 3);
            comp = 5;
        } else { r.bank = PT_R2_CS; r.index = sel - 29; comp = 6; }
        if (comp > 0 && comp < 4)
            for (unsigned k = 0; k < 3; ++k) r.swizzle[k] = (uint8_t)(comp - 1);
        if (comp == 4) for (unsigned k = 0; k < 3; ++k) r.swizzle[k] = 3;
        /* WZY's W comes from the alpha source bank with the same index. */
        if (comp == 6) { r.swizzle[0] = 6; r.swizzle[1] = 2; r.swizzle[2] = 1; }
    } else {
        if (sel < 9) { r.bank = PT_R2_CS; r.index = sel / 3; r.swizzle[0] = sel % 3; }
        else if (sel < 12) { r.bank = PT_R2_AS; r.index = sel - 9; r.swizzle[0] = 3; }
        else if (sel < 15) { r.bank = PT_R2_PRESUB_RGB; r.swizzle[0] = sel - 12; }
        else if (sel == 15) { r.bank = PT_R2_PRESUB_ALPHA; r.swizzle[0] = 3; }
        else r.bank = (uint8_t)(PT_R2_ZERO + sel - 16);
    }
    r.absolute = (uint8_t)((mod >> 1) & 1);
    r.negate = (mod & 1) ? (uint8_t)((1u << r.type) - 1) : 0;
    return r;
}
/*
 * R500 fragment program (r300_state.c optics_r300_program R500 layout): marker, US_CONFIG, US_PIXSIZE, US_FC_CTRL,
 * US_CODE_ADDR, US_CODE_RANGE, US_CODE_OFFSET, then 6 words per instruction (Mesa r500_fragprog_emit.c inst0..5).
 * Field layout: Mesa r300_reg.h R500_INST_*, R500_RGB_ADDR/R500_ALPHA_ADDR, R500_ALU_RGB_*, R500_ALPHA_*,
 * R500_ALU_RGBA_*, R500_TEX_*; read as in Mesa's r500FragmentProgramDump. The IR is filled as decode_us fills it for
 * the R300: rgb/alpha_source = the three addresses of each unit, arguments select a source (CS/AS bank, index =
 * source) or the presubtract result, with R500's per-channel swizzle (R G B A 0 HALF 1 -> IR 0 1 2 3 4 7 5).
 * Refused (explicitly): flow control, predication, ALU result writes, relative addressing, derivative ops (MDH/MDV),
 * SIN/COS, temporaries >= 32, non-identity texture destination swizzles, texture coordinates other than .xy(.w).
 */
#define R500_US_MARKER 0x52355553u
#define R500_INST_NOP_BIT (1u << 9)
static bool r500_arg(unsigned sel, const unsigned swz[3], unsigned nswz, unsigned mod, bool rgb, PtR2ShaderOperand *r)
{
    /* Apple's ATIRadeonX1000 emits swz value 7 in lanes Mesa's compiler never would (Mesa: 4=ZERO for
     * UNUSED, 5=HALF, 6=ONE; fix_hw_swizzle never emits 7 - r500_fragprog_emit.c). Measured: those lanes
     * are don't-care in MAD/D2A with masked results; some alpha lanes look live. optics us-swz7 selects
     * the decode experimentally: 0 refuse (default, prior behaviour), 1 ZERO, 2 ONE, 3 HALF. */
    uint8_t map[8] = {0, 1, 2, 3, 4, 7, 5, 255};
    long swz7 = optics_opt(OPT_US_SWZ7);
    if (swz7 == 1) map[7] = 4; else if (swz7 == 2) map[7] = 7; else if (swz7 == 3) map[7] = 5;
    *r = ref(rgb ? PT_R2_F32X3 : PT_R2_F32, sel == 3 ? (rgb ? PT_R2_PRESUB_RGB : PT_R2_PRESUB_ALPHA)
                                                  : (rgb ? PT_R2_CS : PT_R2_AS), sel == 3 ? 0 : sel);
    for (unsigned k = 0; k < nswz; ++k) {
        uint8_t c = map[swz[k] & 7];
        if (c == 255) return false;
        /* RGB operand swizzle A reads the alpha source of the same slot (IR 6, as R300 SRCnA): Mesa
         * radeon_pair_translate.c allocates the alpha source for a .w in an RGB argument ("src0.xyz = const[0],
         * src0.w = 4.0 (0x48) ... MAD temp[0].xyz, src0.xyz, src0.111, src0.w00") */
        if (rgb && c == 3) c = 6;
        /* The other half of the same rule: source slot n is ONE register whose RGB comes from RGB_ADDRn and whose
         * alpha from ALPHA_ADDRn, so an ALPHA operand's R/G/B swizzle reads the RGB source of its slot (IR bank CS, as
         * the R300 decode's SRCnR/G/B), only A reads the alpha source. Measured (glmark2 conditionals, the US words of
         * the 6144-vertex grid draw): RGB_ADDR0 = t0, ALPHA_ADDR0..2 = c0, ALPHA_INST SRC0.r * SRC0.g - the
         * shader's FragCoord.x * FragCoord.y; reading the alpha source gave c0.x * c0.y = 0 and a black window
         * (conditionals, function, loop). The presubtract source (sel 3) is one register too: RGB from the RGB presub,
         * alpha from the alpha presub, so an alpha operand's srcp.r/g/b reads the RGB presub. Measured (10.6 menu bar,
         * the bar-background US program): RGB presub t0 - c0 = (x+1e5, y, -22, 0.5), ALPHA_INST -srcp.g * c9.r + 1 with
         * c9 = 1/22 - the bar's vertical gradient 1 - y/22; the alpha presub's lane gave the constant 1.09. */
        if (!rgb && c < 3) r->bank = sel == 3 ? PT_R2_PRESUB_RGB : PT_R2_CS;
        /* presubtract: RGB holds .xyz; alpha is computed per lane of the alpha sources (any of .xyzw).
         * An RGB presub operand's A lane reads the ALPHA presub of the same instruction (pa[3]/pa.w) - the
         * guest compiler emits it for scalar broadcasts (glmark2 shadow); Mesa's pair compiler can too. */
        r->swizzle[k] = c;
    }
    r->absolute = (uint8_t)((mod >> 1) & 1);
    r->negate = (mod & 1) ? (uint8_t)((1u << r->type) - 1) : 0;
    return true;
}
static bool r500_sources(uint32_t a, PtR2ShaderOperand src[3])
{
    for (unsigned j = 0; j < 3; ++j) {
        unsigned x = a >> (10 * j) & 0x3ff, idx = x & 0xff, cst = x >> 8 & 1, rel = x >> 9 & 1;
        if (rel) return false;
        if (!cst && (idx & 0x80)) { src[j] = ref(4, PT_R2_INLINE, idx & 0x7f); continue; }   /* inline constant */
        if (!cst && idx >= 32) return false;
        src[j] = ref(4, cst ? PT_R2_CONSTANT : PT_R2_TEMP, idx);
    }
    return true;
}
static PtR2ShaderStatus decode_us_r500(PtR2ShaderIR *p, PtR2ShaderError *e)
{
    const uint32_t *w = p->words; size_t n = p->word_count;
    uint32_t int_const0 = 0;
    if (n >= 4 && w[3]) {   /* US_FC_CTRL set: US_FC_INT_CONST_0 is the last word */
        if (!(w[3] >> 31) || (w[3] & 0x7fffffffu))
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 3, "R500 US: FC_CTRL other than FULL_FC_EN");
        int_const0 = w[--n];
    }
    if (n < 13 || (n - 7) % 6)
        return fail(e, PT_R2_SHADER_LENGTH, w, n, 0, "R500 US header/instruction length mismatch");
    unsigned count = (unsigned)(n - 7) / 6, first = w[4] & 0x1ff;
    /* Flow control: one LOOP..ENDLOOP with BREAKLOOPs, in the form Mesa r500_fragprog_emit.c emits (and
     * ATIRadeonX1000: FC_CTRL FULL_FC_EN, INT_CONST_0 0x000100ff = KR 255 iterations, KG 0, KB 1): LOOP JUMP_FUNC 0x00
     * jumping past ENDLOOP, ENDLOOP JUMP_FUNC 0xff back to LOOP + 1, BREAKLOOP JUMP_FUNC 0xf0/0x0f past ENDLOOP, INT_ADDR 0,
     * no address stack, no else, no pop count. The loop index (KG, KB) is not modelled: an aL-relative source does not
     * decode. */
    int loop_ip = -1, end_ip = -1, loop_exit = -1; unsigned breaks = 0, break_exit[16];
    static const uint8_t rgb_op[11] = {PT_R2_OP_MAD,PT_R2_OP_DP3,PT_R2_OP_DP4,
        PT_R2_OP_D2A,PT_R2_OP_MIN,PT_R2_OP_MAX,255,PT_R2_OP_CND,
        PT_R2_OP_CMP,PT_R2_OP_FRC,PT_R2_OP_SOP};
    static const uint8_t alpha_op[12] = {PT_R2_OP_MAD,PT_R2_OP_DP3,
        PT_R2_OP_MIN,PT_R2_OP_MAX,255,PT_R2_OP_CND,PT_R2_OP_CMP,
        PT_R2_OP_FRC,PT_R2_OP_EXP2,PT_R2_OP_LOG2,PT_R2_OP_RCP,PT_R2_OP_RSQ};
    for (unsigned i = 0; i < count; i++) {
        size_t at = 7 + 6 * i;
        const uint32_t *in = w + at;
        unsigned type = in[0] & 3;
        if (p->step_count >= PT_R2_SHADER_STEPS)
            return fail(e, PT_R2_SHADER_LENGTH, w, n, at, "R500 US: too many steps");
        if (in[0] & R500_INST_NOP_BIT) continue;
        /* predication (RGB_PRED_SEL 5:3, PRED_INV 6, ALPHA_PRED 22, 27:25), WRITE_INACTIVE 7, STAT_WE 31:28 */
        if (in[0] & 0xfe4000f8u)
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "R500 US: predication/ALU-result writes");
        if (type == 2) {
            uint32_t i2 = in[2], i3 = in[3]; unsigned op = i2 & 7, func = i2 >> 8 & 0xff, addr = i3 >> 16 & 0x1ff;
            if (!w[3] || (in[0] & ~0x504u) != 2 || in[1] || in[4] || in[5] || (i3 & 0xfe00ffffu) ||
                (i2 & 0xe0ff00d8u) || (i2 >> 24 & 3) == 3 || (i2 >> 26 & 3) == 3)
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "R500 US: flow control encoding");
            if (op == 1 && func == 0x00 && loop_ip < 0) {
                loop_ip = (int)(first + i); loop_exit = (int)addr; p->loop_start = p->step_count;
            } else if (op == 2 && func == 0xff && loop_ip >= 0 && end_ip < 0 && addr == (unsigned)loop_ip + 1 &&
                       p->step_count > p->loop_start) {
                end_ip = (int)(first + i); p->loop_end = p->step_count - 1;
            } else if (op == 5 && (func == 0xf0 || func == 0x0f) && loop_ip >= 0 && end_ip < 0 && breaks < 16) {
                break_exit[breaks++] = addr;
                PtR2ShaderStep *st = &p->step[p->step_count++];
                st->kind = PT_R2_STEP_BREAK; st->word = (uint32_t)at; st->u.brk.on_true = func == 0xf0;
            } else
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "R500 US: flow control other than one LOOP with BREAKs");
            continue;
        }
        if (type == 3) {
            unsigned unit = in[1] >> 16 & 15, op = in[1] >> 22 & 7, a = in[2];
            if (op > 4 || (a & (1u << 7)) || (a & (1u << 23)) || (a >> 24) != 0xe4 || (in[1] & ~0x0fcf0000u))
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 1, "R500 US: texture opcode/swizzle/addressing");
            if (!op) continue;
            if ((a & 127) >= 32 || (a >> 16 & 127) >= 32)
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 2, "R500 US: texture temporary >= 32");
            PtR2ShaderStep *st = &p->step[p->step_count++];
            st->word = (uint32_t)at; st->kind = PT_R2_STEP_TEX;
            st->u.tex.op = (uint8_t)op; st->u.tex.unit = (uint8_t)unit;
            st->u.tex.src = (uint8_t)(a & 127); st->u.tex.dst = (uint8_t)(a >> 16 & 127);
            st->u.tex.mask = (uint8_t)(in[0] >> 11 & 15);
            st->u.tex.unscaled = (uint8_t)(in[1] >> 27 & 1);   /* R500_TEX_UNSCALED */
            st->u.tex.swizzle = (uint8_t)((a >> 8 & 0xff) == 0xe4 ? 0 : a >> 8 & 0xff);   /* TEX_SRC_S/T/R/Q_SWIZ */
            if (op != 2) p->textures |= 1u << unit;
            continue;
        }
        /* ALU (0) and OUT (1) */
        uint32_t ra = in[1], aa = in[2], ri = in[3], ai = in[4], rgba = in[5];
        unsigned rop = rgba & 15, aop = ai & 15;
        /* RGB MDH (11) / MDV (12): only in Mesa's DDX/DDY form (nir_to_rc.c: B = 1 negated, C = 0), each B lane 1 or
         * 0 (ATIRadeonX1000's GLSL compiler: SWIZ_B 1,1,0 for a two-lane derivative), MOD_B negate, SWIZ_C 0,0,0,
         * MOD_C none.  A lane with B = 0 is modelled as 0. */
        unsigned sb = ri >> 15 & 0x1ff;
        bool deriv = (rop == 11 || rop == 12) && (ri >> 24 & 3) == 1 && (rgba >> 14 & 0x1ff) == 0x124 &&
                     (rgba >> 23 & 3) == 0 && ((sb & 7) == 6 || (sb & 7) == 4) &&
                     ((sb >> 3 & 7) == 6 || (sb >> 3 & 7) == 4) && ((sb >> 6 & 7) == 6 || (sb >> 6 & 7) == 4);
        if ((!deriv && (rop >= 11 || rgb_op[rop] == 255)) || aop >= 12 || alpha_op[aop] == 255)
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 4, "R500 US: ALU opcode (MDH/MDV/SIN/COS/reserved)");
        if (((ri >> 26) & 7) == 7 || ((ai >> 26) & 7) == 7 || (ai & (1u << 11)) || (rgba & (1u << 11)) ||
            (rgba >> 4 & 127) >= 32 || (ai >> 4 & 127) >= 32)
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 3, "R500 US: output modifier/destination addressing");
        PtR2ShaderStep *st = &p->step[p->step_count++];
        st->kind = PT_R2_STEP_US; st->word = (uint32_t)at;
        PtR2ShaderUS *u = &st->u.us;
        if (!r500_sources(ra, u->rgb_source) || !r500_sources(aa, u->alpha_source))
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 1, "R500 US: relative or >= 32 source address");
        u->rgb_op = deriv ? (rop == 11 ? PT_R2_OP_DDX : PT_R2_OP_DDY) : rgb_op[rop]; u->alpha_op = alpha_op[aop];
        u->rgb_presub = (uint8_t)(ra >> 30); u->alpha_presub = (uint8_t)(aa >> 30);
        unsigned rm = (ri >> 26) & 7, am = (ai >> 26) & 7;
        u->rgb_scale = (int8_t)(rm < 4 ? (int)rm : 3 - (int)rm);
        u->alpha_scale = (int8_t)(am < 4 ? (int)am : 3 - (int)am);
        u->rgb_clamp = (uint8_t)(in[0] >> 19 & 1); u->alpha_clamp = (uint8_t)(in[0] >> 20 & 1);
        unsigned swa[3] = {ri >> 2, ri >> 5, ri >> 8}, swb[3] = {ri >> 15, ri >> 18, ri >> 21};
        unsigned swc[3] = {rgba >> 14, rgba >> 17, rgba >> 20};
        unsigned aswa[1] = {ai >> 14}, aswb[1] = {ai >> 21}, aswc[1] = {rgba >> 27};
        if (!r500_arg(ri & 3, swa, 3, ri >> 11 & 3, true, &u->rgb_arg[0]) ||
            !r500_arg(ri >> 13 & 3, swb, 3, ri >> 24 & 3, true, &u->rgb_arg[1]) ||
            !r500_arg(rgba >> 12 & 3, swc, 3, rgba >> 23 & 3, true, &u->rgb_arg[2]) ||
            !r500_arg(ai >> 12 & 3, aswa, 1, ai >> 17 & 3, false, &u->alpha_arg[0]) ||
            !r500_arg(ai >> 19 & 3, aswb, 1, ai >> 24 & 3, false, &u->alpha_arg[1]) ||
            !r500_arg(rgba >> 25 & 3, aswc, 1, rgba >> 30 & 3, false, &u->alpha_arg[2]))
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 3, "R500 US: argument swizzle");
        u->rgb_temp = (uint8_t)(rgba >> 4 & 127); u->rgb_mask = (uint8_t)(in[0] >> 11 & 7);
        u->rgb_output = (uint8_t)(ri >> 29 & 3); u->rgb_output_mask = (uint8_t)(in[0] >> 15 & 7);
        u->alpha_temp = (uint8_t)(ai >> 4 & 127); u->alpha_mask = (uint8_t)(in[0] >> 14 & 1);
        u->alpha_output = (uint8_t)(ai >> 29 & 3); u->alpha_output_mask = (uint8_t)(in[0] >> 18 & 1);
        u->depth_mask = (uint8_t)(ai >> 31 & 1);
        u->result_sel = (uint8_t)(in[0] >> 21 & 1); u->result_op = (uint8_t)(in[0] >> 23 & 3);
        if (u->rgb_output_mask) p->outputs |= 1u << u->rgb_output;
        if (u->alpha_output_mask) p->outputs |= 1u << u->alpha_output;
        p->writes_depth |= u->depth_mask;
    }
    if (loop_ip >= 0) {
        unsigned kr = int_const0 & 0xff;
        bool exits = end_ip >= 0 && (loop_exit == end_ip || loop_exit == end_ip + 1);
        for (unsigned b = 0; b < breaks; ++b) exits = exits && break_exit[b] == (unsigned)end_ip + 1;
        if (!exits || !kr)
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 0, "R500 US: loop addresses or zero iteration count");
        p->loop_count = kr;
    } else if (breaks)
        return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 0, "R500 US: BREAKLOOP outside a loop");
    return PT_R2_SHADER_OK;
}
static PtR2ShaderStatus decode_us(PtR2ShaderIR *p, PtR2ShaderError *e)
{
    if (p->word_count && p->words[0] == R500_US_MARKER) return decode_us_r500(p, e);
    const uint32_t *w = p->words; size_t n = p->word_count;
    if (n < 7) return fail(e, PT_R2_SHADER_LENGTH, w, n, 0, "US header is seven words");
    unsigned co = w[2], a0 = co & 63, na = ((co >> 6) & 63) + 1;
    unsigned t0 = (co >> 13) & 31, nt = ((co >> 18) & 31) + 1;
    if ((w[0] & ~11u) || (co & ~0x007fefffu))
        return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 0, "non-R300 US configuration/offset bits");
    if (a0 + na > 64 || t0 + nt > 32 || n != 7 + nt + 4 * na)
        return fail(e, PT_R2_SHADER_LENGTH, w, n, 2, "US active bank range/length mismatch");
    if (w[1] > 31) return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 1, "US pixel stack above 32 registers");
    unsigned nodes = (w[0] & 3) + 1;
    static const uint8_t rgb_op[11] = {PT_R2_OP_MAD,PT_R2_OP_DP3,PT_R2_OP_DP4,
        PT_R2_OP_D2A,PT_R2_OP_MIN,PT_R2_OP_MAX,255,PT_R2_OP_CND,
        PT_R2_OP_CMP,PT_R2_OP_FRC,PT_R2_OP_SOP};
    static const uint8_t alpha_op[12] = {PT_R2_OP_MAD,PT_R2_OP_DP3,
        PT_R2_OP_MIN,PT_R2_OP_MAX,255,PT_R2_OP_CND,PT_R2_OP_CMP,
        PT_R2_OP_FRC,PT_R2_OP_EXP2,PT_R2_OP_LOG2,PT_R2_OP_RCP,PT_R2_OP_RSQ};
    for (unsigned node = 4 - nodes; node < 4; ++node) {
        uint32_t v = w[3 + node];
        unsigned as = v & 63, ac = ((v >> 6) & 63) + 1;
        unsigned ts = (v >> 12) & 31, tc = ((v >> 17) & 31) + 1;
        if (node == 4 - nodes && !(w[0] & 8)) tc = 0;
        if ((v & 0xff000000u) || as + ac > na || (tc && ts + tc > nt))
            return fail(e, PT_R2_SHADER_ENCODING, w, n, 3 + node, "US node exceeds captured banks");
        for (unsigned k = ts; tc && k < ts + tc; ++k) {
            size_t at = 7 + k; uint32_t t = w[at]; unsigned op = (t >> 15) & 7;
            if ((t & ~0x0003ffdfu) || op > 4)
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "US texture encoding/opcode");
            if (!op) continue;
            PtR2ShaderStep *s = &p->step[p->step_count++];
            s->kind = PT_R2_STEP_TEX; s->word = (uint32_t)at;
            s->u.tex.op = (uint8_t)op; s->u.tex.src = t & 31;
            s->u.tex.dst = (t >> 6) & 31; s->u.tex.unit = (t >> 11) & 15;
            if (op != 2) p->textures |= 1u << s->u.tex.unit;
        }
        for (unsigned k = as; k < as + ac; ++k) {
            size_t at = 7 + nt + k;
            uint32_t ra = w[at], aa = w[at + na], ri = w[at + 2 * na], ai = w[at + 3 * na];
            unsigned rop = (ri >> 23) & 15, aop = (ai >> 23) & 15;
            if (rop >= 11 || aop >= 12 || rgb_op[rop] == 255 || alpha_op[aop] == 255 ||
                ((ri >> 27) & 7) == 7 || ((ai >> 27) & 7) == 7 ||
                (ra & 0x80000000u) || (aa & 0xf0000000u))
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "US ALU opcode/modifier/address encoding");
            PtR2ShaderStep *s = &p->step[p->step_count++];
            s->kind = PT_R2_STEP_US; s->word = (uint32_t)at;
            PtR2ShaderUS *u = &s->u.us;
            u->rgb_op = rgb_op[rop]; u->alpha_op = alpha_op[aop];
            u->rgb_presub = (ri >> 21) & 3; u->alpha_presub = (ai >> 21) & 3;
            unsigned rm = (ri >> 27) & 7, am = (ai >> 27) & 7;
            u->rgb_scale = (int8_t)(rm < 4 ? (int)rm : 3 - (int)rm);
            u->alpha_scale = (int8_t)(am < 4 ? (int)am : 3 - (int)am);
            u->rgb_clamp = (ri >> 30) & 1; u->alpha_clamp = (ai >> 30) & 1;
            for (unsigned j = 0; j < 3; ++j) {
                unsigned r = (ra >> (6 * j)) & 63, a = (aa >> (6 * j)) & 63;
                u->rgb_source[j] = ref(4, r & 32 ? PT_R2_CONSTANT : PT_R2_TEMP, r & 31);
                u->alpha_source[j] = ref(4, a & 32 ? PT_R2_CONSTANT : PT_R2_TEMP, a & 31);
                unsigned sel = (ai >> (7 * j)) & 31;
                if (sel > 18) return fail(e, PT_R2_SHADER_ENCODING, w, n, at + 3 * na, "reserved US alpha selector");
                u->rgb_arg[j] = us_select((ri >> (7 * j)) & 31, (ri >> (7 * j + 5)) & 3, true);
                u->alpha_arg[j] = us_select(sel, (ai >> (7 * j + 5)) & 3, false);
            }
            u->rgb_temp = (ra >> 18) & 31; u->rgb_mask = (ra >> 23) & 7;
            u->rgb_output = (ra >> 29) & 3; u->rgb_output_mask = (ra >> 26) & 7;
            u->alpha_temp = (aa >> 18) & 31; u->alpha_mask = (aa >> 23) & 1;
            u->alpha_output = (aa >> 25) & 3; u->alpha_output_mask = (aa >> 24) & 1;
            u->depth_mask = (aa >> 27) & 1;
            if (u->rgb_output_mask) p->outputs |= 1u << u->rgb_output;
            if (u->alpha_output_mask) p->outputs |= 1u << u->alpha_output;
            p->writes_depth |= u->depth_mask;
        }
    }
    return PT_R2_SHADER_OK;
}
/* Math engine opcodes. Only the IEEE variants share US operation semantics; DX/FF have their own zero rules. */
static uint8_t math_op(unsigned op)
{
    switch (op) {
    case 0: return PT_R2_OP_NOP;
    /* The DX partial-precision EXP/LOG (1, 2) and LOG_FULL (12) as their full-precision forms, EXP_BASEE_FF (3; its
     * operand in the third source, as Tiger's fog programs place it), POWER_FUNC_FF (5; base in the first source, exponent
     * in the third), its clamped forms CLAMP_B and CLAMP_B1 (13, 14; Approximation: unclamped) and CLAMP_01 (15), SIN and
     * COS (16, 17). Halo's PVS programs use them. */
    case 1: return PT_R2_OP_EXP2;
    case 2: case 12: return PT_R2_OP_LOG2;
    case 3: return PT_R2_OP_EXPE;
    case 5: case 13: case 14: return PT_R2_OP_POW;
    case 15: return PT_R2_OP_POW01;
    case 16: return PT_R2_OP_SIN;
    case 17: return PT_R2_OP_COS;
    case 4: return PT_R2_OP_LIT;
    case 6: return PT_R2_OP_RCP_DX;
    case 7: return PT_R2_OP_RCP_FF;
    case 8: return PT_R2_OP_RSQ_DX;
    case 9: return PT_R2_OP_RSQ_FF;
    case 10: return PT_R2_OP_MUL;
    case 11: return PT_R2_OP_EXP2;
    case 18: return PT_R2_OP_LOG2;
    case 19: return PT_R2_OP_RCP;
    case 20: return PT_R2_OP_RSQ;
    case 21: return PT_R2_OP_PSET_EQ;
    case 22: return PT_R2_OP_PSET_GT;
    case 23: return PT_R2_OP_PSET_GTE;
    case 24: return PT_R2_OP_PSET_NEQ;
    default: return 255;
    }
}
/* REG_TYPE 1:0 (temporary, input, constant, alternate temporary), ABS 3, OFFSET 12:5. ADDR_MODE is bit 31 (high) and
 * bit 4 (low): 0 absolute, 1 relative to the A0 component ADDR_SEL 30:29 (R5xx Acceleration 7.5); relative is accepted
 * for constants only, the loop-index mode not at all. */
static bool pvs_source(uint32_t x, unsigned type, PtR2ShaderOperand *r)
{
    static const uint8_t bank[4] = {PT_R2_TEMP, PT_R2_INPUT, PT_R2_CONSTANT, PT_R2_ALT_TEMP};
    static const unsigned limit[4] = {128, 32, 256, 20};
    unsigned b = x & 3, idx = (x >> 5) & 255, relative = (x >> 4) & 1;
    if ((x & 0x80000000u) || (relative ? b != 2 : (x & 0x60000000u) != 0) || idx >= limit[b]) return false;
    *r = ref(type, bank[b], idx); r->absolute = (x >> 3) & 1;
    if (relative) r->relative = (uint8_t)(1 + ((x >> 29) & 3));
    return true;
}
static PtR2ShaderStatus decode_pvs(PtR2ShaderIR *p, PtR2ShaderError *e)
{
    const uint32_t *w = p->words; size_t n = p->word_count;
    if (p->flow) {   /* the four flow-control words follow the instructions */
        if (n < 6 || w[n - 4] != p->flow) return fail(e, PT_R2_SHADER_LENGTH, w, n, 0, "PVS flow-control words missing");
        n -= 4;
    }
    if (n < 2) return fail(e, PT_R2_SHADER_LENGTH, w, n, 0, "PVS header is two words");
    unsigned first = w[0] & 1023, last = (w[0] >> 20) & 1023;
    /* R500: instruction slots 0-1023 (Mesa R500_VS_MAX_ALU); one program still fits PT_R2_SHADER_WORDS */
    if (last < first || last >= 1024 || n != 2 + 4 * (last - first + 1))
        return fail(e, PT_R2_SHADER_LENGTH, w, n, 0, "PVS instruction range/length mismatch");
    if ((w[0] >> 30) || (w[1] & ~1023u))
        return fail(e, PT_R2_SHADER_ENCODING, w, n, 0, "reserved PVS code-control bits");
    if (p->flow) {
        /* LOOP (2) in slot 0 only. R500 ADDRS_LW_0: ACT_ADRS 15:0, LOOP_CNT_JMP_INST 31:16; ADDRS_UW_0: LAST_INST 15:0,
         * RTN_INST 31:16 (Mesa r300_reg.h). Observed (ATIRadeonX1000, 24 586 draws): ACT 4, count 255, RTN 5, LAST 11,
         * LOOP_INDEX_0 0x100, the instruction at ACT the ME_PRED_SET_EQ of 0 that Mesa puts before a loop. Accepted:
         * the body RTN..LAST right after ACT, a count of at least one; the loop index (aL) is not modelled (a source
         * relative to it does not decode). */
        uint32_t lw = w[n + 1], uw = w[n + 2];
        unsigned act = lw & 0xffff, count = lw >> 16, end = uw & 0xffff, rtn = uw >> 16;
        if (p->flow != 2 || rtn != act + 1 || rtn < first || end < rtn || end > last || !count)
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, p->word_count, 0, "PVS flow control other than one LOOP in slot 0");
        p->loop_start = rtn - first; p->loop_end = end - first; p->loop_count = count;
    }
    static const uint8_t vector_op[26] = {PT_R2_OP_NOP,PT_R2_OP_DP4,PT_R2_OP_MUL,
        PT_R2_OP_ADD,PT_R2_OP_MAD,PT_R2_OP_DST,PT_R2_OP_FRC,PT_R2_OP_MAX,
        PT_R2_OP_MIN,PT_R2_OP_SGE,PT_R2_OP_SLT,PT_R2_OP_M2ADD,255,PT_R2_OP_ARL,PT_R2_OP_ARR,
        255,255,255,255,255,255,255,255,   /* PRED_SET_*_PUSH, COND_WRITE_*: not modelled */
        PT_R2_OP_CMUX_EQ,PT_R2_OP_CMUX_GT,PT_R2_OP_CMUX_GTE};
    for (size_t at = 2; at < n; at += 4) {
        uint32_t d = w[at]; unsigned op = d & 63, dst = (d >> 8) & 15;
        bool math = (d & 64) != 0, dual = (d >> 28) & 1, macro = (d & 128) != 0;
        /* Destination types: temporary 0, A0 1 (FLT2FIX only), output 2, output with X replicated 3, alternate temporary
         * 4. A dual-math step pairs a vector op with the math op in its third source word; its vector half cannot write
         * ATRM. A macro step is MAD (0) or M2ADD (1) with three distinct temporaries, which the hardware splits into two
         * clocks. */
        bool pred = (d >> 26) & 1;
        if ((d & 0xe0001000u) || (((d >> 27) & 1) && !pred) || (pred && dual) || dst > 4 ||
            (dual && (math || macro || dst == 4 || dst == 1)) || (macro && (math || op > 1)))
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "PVS macro/predication/relative destination/type");
        uint8_t typed_op = macro ? (op ? PT_R2_OP_M2ADD : PT_R2_OP_MAD) : math ? math_op(op) : op < 26 ? vector_op[op] : 255;
        if (typed_op == 255) return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "PVS opcode not implemented in P1a");
        if ((dst == 1) != (typed_op == PT_R2_OP_ARL || typed_op == PT_R2_OP_ARR) || (dst == 1 && ((d >> 13) & 127)))
            return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at, "PVS FLT2FIX other than into A0, or A0 from another op");
        if (dual && (typed_op == PT_R2_OP_MAD || typed_op == PT_R2_OP_M2ADD || typed_op == PT_R2_OP_CMUX_EQ ||
                     typed_op == PT_R2_OP_CMUX_GT || typed_op == PT_R2_OP_CMUX_GTE))
            return fail(e, PT_R2_SHADER_ENCODING, w, n, at, "PVS dual-math vector op with three sources");
        PtR2ShaderStep *s = &p->step[p->step_count++];
        s->kind = PT_R2_STEP_PVS; s->word = (uint32_t)at;
        PtR2ShaderPVS *v = &s->u.pvs; v->op = typed_op;
        v->dst_bank = dst == 0 ? PT_R2_TEMP : dst == 4 ? PT_R2_ALT_TEMP : dst == 1 ? PT_R2_ADDR : PT_R2_OUTPUT;
        v->dst = (d >> 13) & 127; v->mask = (d >> 20) & 15;
        v->replicate_x = dst == 3; v->clamp = (d >> (math ? 25 : 24)) & 1;
        v->pred = pred ? (uint8_t)(1 + ((d >> 27) & 1)) : 0;
        if (v->dst >= (dst == 4 ? 20 : dst != 0 ? 32 : 128))
            return fail(e, PT_R2_SHADER_ENCODING, w, n, at, "PVS output index exceeds OVM/ATRM");
        if ((dst == 2 || dst == 3) && v->mask) p->outputs |= 1u << v->dst;
        /* Operands the op does not read (the driver fills them with copies of others, observed: DP4/ADD naming input 18,
         * input 68) are zero: neither decoded nor counted by the interface check or the input/constant counts. */
        unsigned used = typed_op == PT_R2_OP_NOP ? 0 : typed_op == PT_R2_OP_MAD || typed_op == PT_R2_OP_M2ADD || typed_op == PT_R2_OP_LIT || typed_op == PT_R2_OP_POW || typed_op == PT_R2_OP_POW01 ||
            typed_op == PT_R2_OP_CMUX_EQ || typed_op == PT_R2_OP_CMUX_GT || typed_op == PT_R2_OP_CMUX_GTE ? 3 :
            typed_op == PT_R2_OP_FRC || typed_op == PT_R2_OP_ARL || typed_op == PT_R2_OP_ARR || (math && typed_op != PT_R2_OP_MUL) ? 1 : 2;
        for (unsigned j = 0; j < (dual ? 2u : 3u); ++j) {
            uint32_t x = w[at + 1 + (j == 0 && !dual && typed_op == PT_R2_OP_EXPE ? 2 : j)];
            if (j >= used) { v->arg[j] = ref(math ? PT_R2_F32 : PT_R2_F32X4, PT_R2_ZERO, 0); continue; }
            PtR2ShaderOperand *r = &v->arg[j];
            if (!pvs_source(x, math ? PT_R2_F32 : PT_R2_F32X4, r))
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 1 + j, "PVS relative source or out-of-range register");
            for (unsigned k = 0; k < 4; ++k) {
                unsigned sw = (x >> (13 + 3 * k)) & 7;
                if (sw > 5) return fail(e, PT_R2_SHADER_ENCODING, w, n, at + 1 + j, "reserved PVS swizzle");
                r->swizzle[k] = (uint8_t)sw;
            }
            if (math) { r->swizzle[0] = r->swizzle[3]; r->negate = (x >> 28) & 1; }
            else r->negate = (x >> 25) & 15;
        }
        if (dual) {
            /* The dual math word: source 12:0 as above, SWIZZLE_X 15:13, SWIZZLE_Y 18:16, ATRM destination 20:19,
             * opcode 24:21 with its MSB in bit 2, NEGATE_X 25, NEGATE_Y 26, write lane 28:27. */
            uint32_t x = w[at + 3]; unsigned sx = (x >> 13) & 7, sy = (x >> 16) & 7;
            v->dual_op = math_op(((x >> 21) & 15) | ((x >> 2) & 1) << 4);
            if (v->dual_op == 255 || v->dual_op == PT_R2_OP_LIT || v->dual_op >= PT_R2_OP_PSET_EQ || v->dual_op == PT_R2_OP_POW || v->dual_op == PT_R2_OP_POW01 || !pvs_source(x, PT_R2_F32X4, &v->arg[2]) ||
                v->arg[2].relative || sx > 5 || sy > 5)
                return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, at + 3, "PVS dual math opcode/source not implemented");
            v->arg[2].swizzle[0] = (uint8_t)sx;
            for (unsigned k = 1; k < 4; ++k) v->arg[2].swizzle[k] = (uint8_t)sy;
            v->arg[2].negate = (x >> 25) & 3;
            v->dual_dst = (x >> 19) & 3; v->dual_lane = (x >> 27) & 3; v->dual_clamp = (d >> 25) & 1;
        }
    }
    return PT_R2_SHADER_OK;
}
PtR2ShaderStatus pt_r2_shader_decode(PtR2ShaderStage stage,
    PtR2ShaderPrecision precision, const uint32_t *w, size_t n,
    uint32_t flow, PtR2ShaderIR *p, PtR2ShaderError *e)
{
    if (e) memset(e, 0, sizeof(*e));
    if (!p || !w || !n || n > PT_R2_SHADER_WORDS)
        return fail(e, PT_R2_SHADER_ARGUMENT, NULL, 0, 0, "null input or word-count bound");
    memset(p, 0, sizeof(*p));
    if ((precision != PT_R2_SHADER_FP32_SEPARATE && precision != PT_R2_SHADER_FP32_FTZ0) ||
        (stage != PT_R2_SHADER_US && stage != PT_R2_SHADER_PVS))
        return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 0, "unknown stage or precision profile");
    if (flow && stage != PT_R2_SHADER_PVS) return fail(e, PT_R2_SHADER_UNSUPPORTED, w, n, 0, "flow control outside PVS");
    p->stage = stage; p->precision = precision; p->word_count = (uint32_t)n; p->flow = flow;
    memcpy(p->words, w, n * sizeof(*w));
    PtR2ShaderStatus s = stage == PT_R2_SHADER_US ? decode_us(p, e) : decode_pvs(p, e);
    if (s == PT_R2_SHADER_OK) p->tag = IR_TAG;
    return s;
}
PtR2ShaderStatus pt_r2_shader_validate(const PtR2ShaderIR *p,
    const PtR2ShaderInterface *i, PtR2ShaderError *e)
{
    if (!p || !i || p->tag != IR_TAG || p->word_count > PT_R2_SHADER_WORDS || p->step_count > PT_R2_SHADER_STEPS)
        return fail(e, PT_R2_SHADER_IR, NULL, 0, 0, "invalid IR header");
    /* Re-decoding is bounded and also validates every typed operand, mask,
     * tag and inactive byte. This keeps hand-crafted/corrupted IR from
     * bypassing the raw-word trust boundary in interpreter or emitter. */
    PtR2ShaderIR *expected = malloc(sizeof *expected);   /* heap: a 512-instruction IR is too large for a thread stack */
    if (!expected) return fail(e, PT_R2_SHADER_IR, NULL, 0, 0, "out of memory");
    PtR2ShaderStatus s = pt_r2_shader_decode((PtR2ShaderStage)p->stage,
        (PtR2ShaderPrecision)p->precision, p->words, p->word_count, p->flow, expected, e);
    if (s != PT_R2_SHADER_OK) { free(expected); return s; }
    int differs = memcmp(p, expected, sizeof(*p)) != 0; free(expected);
    if (differs)
        return fail(e, PT_R2_SHADER_IR, p->words, p->word_count, 0, "IR differs from canonical decoded program");
    return pt_r2_shader_check_interface(p, i, e);
}
PtR2ShaderStatus pt_r2_shader_check_interface(const PtR2ShaderIR *p,
    const PtR2ShaderInterface *i, PtR2ShaderError *e)
{
    if (!p || !i || p->tag != IR_TAG || p->step_count > PT_R2_SHADER_STEPS)
        return fail(e, PT_R2_SHADER_IR, NULL, 0, 0, "invalid IR header");
    if (i->abi != PT_R2_SHADER_ABI || i->input_count > 32 || !i->output_count || i->output_count > 32 ||
        i->constant_count > 256 || i->semantic_count > PT_R2_SHADER_INTERFACE_WORDS ||
        (i->texture_mask & ~65535u) || (p->textures & ~i->texture_mask) ||
        (i->output_count < 32 && (p->outputs >> i->output_count)))
        return fail(e, PT_R2_SHADER_INTERFACE, p->words, p->word_count, 0, "interface ABI/count/binding mismatch");
    for (unsigned u = 0; u < 16; ++u)
        if ((i->texture_mask & (1u << u)) && i->texture_dimension[u] > 2)
            return fail(e, PT_R2_SHADER_INTERFACE, p->words, p->word_count, 0, "unsupported texture dimension");
    for (unsigned k = 0; k < p->step_count; ++k) {
        const PtR2ShaderStep *st = &p->step[k];
        const PtR2ShaderOperand *args = st->kind == PT_R2_STEP_PVS ? st->u.pvs.arg : NULL;
        unsigned count = args ? 3 : 0;
        if (st->kind == PT_R2_STEP_US) { args = st->u.us.rgb_source; count = 6; }
        for (unsigned a = 0; a < count; ++a) {
            /* rgb_source/alpha_source are distinct arrays: do not walk
             * off an array object even though the structs are adjacent. */
            const PtR2ShaderOperand *r = st->kind == PT_R2_STEP_US ?
                (a < 3 ? &st->u.us.rgb_source[a] : &st->u.us.alpha_source[a - 3]) : &args[a];
            if ((r->bank == PT_R2_CONSTANT && r->index >= i->constant_count) ||
                (r->bank == PT_R2_INPUT && r->index >= i->input_count))
                return fail(e, PT_R2_SHADER_INTERFACE, p->words, p->word_count, st->word, "source register absent from interface");
        }
    }
    if (e) memset(e, 0, sizeof(*e));
    return PT_R2_SHADER_OK;
}
PtR2ShaderStatus pt_r2_shader_key(const PtR2ShaderIR *p,
    const PtR2ShaderInterface *i, void *data, size_t cap, size_t *needed,
    PtR2ShaderError *e)
{
    PtR2ShaderStatus s = pt_r2_shader_validate(p, i, e);
    if (s != PT_R2_SHADER_OK) return s;
    size_t n = 4 * (10 + 16 + i->semantic_count + p->word_count);
    if (needed) *needed = n;
    if (!data || cap < n) return fail(e, PT_R2_SHADER_BUFFER, NULL, 0, 0, "cache-key buffer too small");
    uint8_t *b = data; size_t at = 0;
    uint32_t head[10] = {IR_TAG, p->stage, p->precision, p->word_count, i->abi,
        i->input_count, i->output_count, i->constant_count, i->texture_mask, i->semantic_count};
    for (size_t k = 0; k < 10 + 16 + i->semantic_count + p->word_count; ++k) {
        uint32_t v = k < 10 ? head[k] : k < 26 ?
            ((i->texture_mask & (1u << (k - 10))) ? i->texture_dimension[k - 10] : 0) :
            k < 26 + i->semantic_count ? i->semantic[k - 26] : p->words[k - 26 - i->semantic_count];
        for (unsigned j = 0; j < 4; ++j) b[at++] = (uint8_t)(v >> (8 * j));
    }
    return PT_R2_SHADER_OK;
}
