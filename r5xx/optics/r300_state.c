#include <stdio.h>
/* SPDX-License-Identifier: GPL-2.0-or-later
 * Register facts: AMD R3xx reference, Mesa r300_reg.h and Linux radeon_reg.h.
 * Register shadow and shader upload frontend. Not a complete PCI/2D/VAP/RS device. */
#include "r300_state.h"
#include <stdlib.h>
#include <string.h>
enum {REG_WORDS=0x8000/4,PVS_WORDS=2048*4};   /* R500: code 0-1023, constants 1024-1535, UCP 1536+ (Mesa r300_reg.h R500_PVS_*_START) */
struct OpticsR300State {
    uint32_t reg[REG_WORDS],pvs[PVS_WORDS],upload;
    uint8_t source[REG_WORDS],pvs_source[PVS_WORDS],upload_valid,zero_reset;
    uint64_t us_generation,pvs_generation;
    /* R500: fragment program memory, filled through GA_US_VECTOR_INDEX/DATA (Mesa r300_fs.c, r300_emit.c):
     * 512 instructions of 6 words, 256 constants of 4; the index auto-increments after each vector. */
    uint32_t us5_inst[512*6],us5_const[256*4],us5_index,us5_word;
    uint8_t us5_inst_source[512*6],us5_const_source[256*4],us5_type,us5_valid;
};
OpticsR300State *optics_r300_state_create(int zero) {
    OpticsR300State *s=calloc(1,sizeof *s);if(s){s->zero_reset=!!zero;optics_r300_state_reset(s);}return s;
}
void optics_r300_state_destroy(OpticsR300State *s) {free(s);}
void optics_r300_state_reset(OpticsR300State *s) {
    if(!s)return;unsigned zero=s->zero_reset;uint64_t us=s->us_generation,pvs=s->pvs_generation;
    memset(s,0,sizeof *s);s->zero_reset=(uint8_t)zero;s->us_generation=us+1;s->pvs_generation=pvs+1;
    if(zero){memset(s->source+0x1c00/4,OPTICS_VIRTUAL_RESET,(0x5000-0x1c00)/4);memset(s->pvs_source,OPTICS_VIRTUAL_RESET,sizeof s->pvs_source);s->upload_valid=1;}
}
static int external(uint32_t a) {
    /* Only these shader-storage writes have implemented pure semantics here.
     * Other registers require explicit coordinator dispatch; an unknown port
     * must never become a successful no-op merely because it lies in 3D space. */
    return !(a==0x2200||a==0x2208||a==0x22d0||a==0x22d8||a==0x22dc||a==0x4250||a==0x4254||   /* R500: GA_US_VECTOR */
        a==0x2290||a==0x2500||a==0x2504||   /* PVS flow control slot 0: LOOP_INDEX_0, R500 ADDRS_LW_0/UW_0 */
        a==0x4600||a==0x4604||a==0x4608||(a>=0x4610&&a<=0x461c)||
        (a>=0x4620&&a<0x46a0)||(a>=0x46c0&&a<0x4ac0)||
        (a>=0x4c00&&a<0x4e00));
}
OpticsStateResult optics_r300_read(const OpticsR300State *s,uint32_t a,uint32_t *v,uint8_t *source) {
    if(!s||!v||(a&3)||a>=0x8000)return OPTICS_STATE_RANGE;
    if(!s->source[a/4])return OPTICS_STATE_UNKNOWN;
    *v=s->reg[a/4];if(source)*source=s->source[a/4];return OPTICS_STATE_OK;
}
OpticsStateResult optics_r300_accept_register(OpticsR300State *s,uint32_t a,uint32_t v,uint8_t source) {
    if(!s||(a&3)||a>=0x8000||!source||source>OPTICS_VIRTUAL_RESET)return OPTICS_STATE_RANGE;
    s->reg[a/4]=v;s->source[a/4]=source;return OPTICS_STATE_OK;
}
OpticsStateResult optics_r300_write(OpticsR300State *s,uint32_t a,uint32_t v) {
    if(!s||(a&3)||a>=0x8000)return OPTICS_STATE_RANGE;
    if(external(a))return OPTICS_STATE_EXTERNAL;
    if(a==0x4250) {   /* R500_GA_US_VECTOR_INDEX: index 8:0 (512 instructions), TYPE_CONST bit 16 */
        s->us5_index=v&0x1ff;s->us5_type=(uint8_t)(v>>16&1);s->us5_word=0;s->us5_valid=1;
        if(s->us5_type&&s->us5_index>=256)return OPTICS_STATE_RANGE;
    } else if(a==0x4254) {   /* R500_GA_US_VECTOR_DATA */
        if(!s->us5_valid)return OPTICS_STATE_UNKNOWN;
        unsigned per=s->us5_type?4:6,limit=s->us5_type?256:512;
        if(s->us5_index>=limit)return OPTICS_STATE_RANGE;
        if(s->us5_type){s->us5_const[s->us5_index*4+s->us5_word]=v;s->us5_const_source[s->us5_index*4+s->us5_word]=OPTICS_OBSERVED;}
        else{s->us5_inst[s->us5_index*6+s->us5_word]=v;s->us5_inst_source[s->us5_index*6+s->us5_word]=OPTICS_OBSERVED;s->us_generation++;}
        if(++s->us5_word==per){s->us5_word=0;s->us5_index++;}
    } else if(a==0x2200) {
        if((v&~0x7ffu)||(v&0x7ffu)>=2048)return OPTICS_STATE_RANGE;   /* R500: 2048 vectors */
        s->upload=v*4;s->upload_valid=1;
    } else if(a==0x2208) {
        if(!s->upload_valid)return OPTICS_STATE_UNKNOWN;if(s->upload>=PVS_WORDS)return OPTICS_STATE_RANGE;
        if(s->upload<1024*4)s->pvs_generation++;   /* R500: code area below the constants at 1024 */
        s->pvs[s->upload]=v;s->pvs_source[s->upload++]=OPTICS_OBSERVED;
    }
    if((a>=0x4600&&a<0x4ac0)||(a>=0x4c00&&a<0x4c10))s->us_generation++;   /* R500: US_FC_INT_CONST_0-3 */
    if(a==0x22d0||a==0x22d8||a==0x22dc||a==0x2290||a==0x2500||a==0x2504)s->pvs_generation++;
    return optics_r300_accept_register(s,a,v,OPTICS_OBSERVED);
}
OpticsStateResult optics_r300_packet(OpticsR300State *s,const PtR2Pm4Packet *p,OpticsStateEffect *effect) {
    if(effect)*effect=OPTICS_EFFECT_NONE;if(!s||!p||!effect)return OPTICS_STATE_RANGE;
    if(p->type==2)return OPTICS_STATE_OK;
    if(p->type==3) {
        switch(p->opcode) {
        case 0x10:return OPTICS_STATE_OK;
        case 0x26:*effect=OPTICS_EFFECT_BARRIER;break;
        case 0x28:case 0x29:case 0x2a:case 0x34:case 0x35:case 0x36:*effect=OPTICS_EFFECT_DRAW;break;
        case 0x2f:*effect=OPTICS_EFFECT_VERTEX_ARRAYS;break;
        case 0x33:*effect=OPTICS_EFFECT_INDEX_BUFFER;break; /* NOT an indirect command buffer. */
        case 0x32:case 0x37:case 0x38:case 0x91:case 0x92:case 0x94:case 0x9b:*effect=OPTICS_EFFECT_2D;break;
        default:return OPTICS_STATE_UNSUPPORTED;
        }return OPTICS_STATE_EXTERNAL;
    }
    if(p->type>1)return OPTICS_STATE_UNSUPPORTED;
    uint32_t upload=s->upload;int valid=s->upload_valid;
    for(uint32_t i=0;i<p->words;i++) {
        uint32_t a,v;if(!pt_r2_pm4_write(p,i,&a,&v))return OPTICS_STATE_RANGE;
        if(external(a)){*effect=a==0x1720?OPTICS_EFFECT_BARRIER:OPTICS_EFFECT_CONTROL;return OPTICS_STATE_EXTERNAL;}
        if(a==0x2200){if((v&~0x7ffu)||(v&0x7ffu)>=2048)return OPTICS_STATE_RANGE;   /* R500: 2048 vectors */upload=v*4;valid=1;}
        if(a==0x2208){if(!valid)return OPTICS_STATE_UNKNOWN;if(upload++>=PVS_WORDS)return OPTICS_STATE_RANGE;}
    }
    for(uint32_t i=0;i<p->words;i++){uint32_t a,v;pt_r2_pm4_write(p,i,&a,&v);if(optics_r300_write(s,a,v)!=OPTICS_STATE_OK)return OPTICS_STATE_RANGE;}
    return OPTICS_STATE_OK;
}
static OpticsStateResult append_reg(const OpticsR300State *s,OpticsR300Program *out,uint32_t a) {
    if(out->count>=PT_R2_SHADER_WORDS)return OPTICS_STATE_RANGE;uint8_t source=0;uint32_t value=0;
    OpticsStateResult r=optics_r300_read(s,a,&value,&source);if(r!=OPTICS_STATE_OK)return r;
    out->words[out->count]=value;out->source[out->count++]=source;return OPTICS_STATE_OK;
}
char optics_r300_us_diag[160];   /* development: why the last US program read failed */
OpticsStateResult optics_r300_program(const OpticsR300State *s,PtR2ShaderStage stage,OpticsR300Program *out) {
    if(!s||!out)return OPTICS_STATE_RANGE;memset(out,0,sizeof *out);
    if(stage==PT_R2_SHADER_US) {
        /* R500: header (marker, US_CONFIG, US_PIXSIZE, US_FC_CTRL, US_CODE_ADDR, US_CODE_RANGE, US_CODE_OFFSET), then
         * the 6 words of each instruction from US_CODE_ADDR start to end (Mesa r300_fs.c R500 emit). */
        uint32_t ca;OpticsStateResult r=optics_r300_read(s,0x4630,&ca,NULL);if(r!=OPTICS_STATE_OK)return r;
        unsigned first=ca&0x1ff,last=ca>>16&0x1ff;
        snprintf(optics_r300_us_diag,sizeof optics_r300_us_diag,"US_CODE_ADDR %#x (%u..%u)",ca,first,last);
        if(last<first||7+6*(last-first+1)>PT_R2_SHADER_WORDS){snprintf(optics_r300_us_diag,sizeof optics_r300_us_diag,"US_CODE_ADDR %#x (%u..%u): %u words > %u",ca,first,last,7+6*(last-first+1),(unsigned)PT_R2_SHADER_WORDS);return OPTICS_STATE_RANGE;}
        out->words[out->count]=OPTICS_R500_US_MARKER;out->source[out->count++]=OPTICS_OBSERVED;
        const uint32_t header[]={0x4600,0x4604,0x4624,0x4630,0x4634,0x4638};
        for(unsigned i=0;i<6;i++)if((r=append_reg(s,out,header[i]))!=OPTICS_STATE_OK){snprintf(optics_r300_us_diag,sizeof optics_r300_us_diag,"US_CODE_ADDR %#x: header reg %#x unobserved",ca,header[i]);return r;}
        for(unsigned i=first*6;i<(last+1)*6;i++){
            if(!s->us5_inst_source[i]){snprintf(optics_r300_us_diag,sizeof optics_r300_us_diag,"US_CODE_ADDR %#x (%u..%u): instruction word %u (inst %u) never written",ca,first,last,i,i/6);return OPTICS_STATE_UNKNOWN;}
            out->words[out->count]=s->us5_inst[i];out->source[out->count++]=s->us5_inst_source[i];
        }
        /* flow control on (US_FC_CTRL, header word 3): the loop count register US_FC_INT_CONST_0 follows (decoder) */
        /* never written (glmark2 function/loop: "US program state incomplete" for every draw): 0, a zero iteration
         * count, so only a program that has a LOOP is refused (by the decoder), not one with FC_CTRL set for branches */
        if(out->words[3]){
            if(out->count>=PT_R2_SHADER_WORDS)return OPTICS_STATE_RANGE;
            uint32_t v=0;uint8_t src=OPTICS_VIRTUAL_RESET;
            if(optics_r300_read(s,0x4c00,&v,&src)!=OPTICS_STATE_OK){v=0;src=OPTICS_VIRTUAL_RESET;}
            out->words[out->count]=v;out->source[out->count++]=src;
        }
        out->generation=s->us_generation;return OPTICS_STATE_OK;
    }
    if(stage==PT_R2_SHADER_US+100) {   /* R300 US (not reached on R500) */
        uint32_t co;OpticsStateResult r=optics_r300_read(s,0x4608,&co,NULL);if(r!=OPTICS_STATE_OK)return r;
        unsigned first=co&63,count=((co>>6)&63)+1,tex=(co>>13)&31,nt=((co>>18)&31)+1;
        if(first+count>64||tex+nt>32)return OPTICS_STATE_RANGE;
        const uint32_t header[]={0x4600,0x4604,0x4608,0x4610,0x4614,0x4618,0x461c};
        for(unsigned i=0;i<7;i++)if((r=append_reg(s,out,header[i]))!=OPTICS_STATE_OK)return r;
        for(unsigned i=0;i<nt;i++)if((r=append_reg(s,out,0x4620+4*(tex+i)))!=OPTICS_STATE_OK)return r;
        for(unsigned b=0;b<4;b++)for(unsigned i=0;i<count;i++)if((r=append_reg(s,out,0x46c0+b*0x100+4*(first+i)))!=OPTICS_STATE_OK)return r;
        out->generation=s->us_generation;return OPTICS_STATE_OK;
    }
    if(stage==PT_R2_SHADER_PVS) {
        OpticsStateResult r=append_reg(s,out,0x22d0);if(r!=OPTICS_STATE_OK)return r;
        r=append_reg(s,out,0x22d8);if(r!=OPTICS_STATE_OK)return r;
        unsigned first=out->words[0]&1023,last=(out->words[0]>>20)&1023;if(last<first||last>=1024||last-first>=256)return OPTICS_STATE_RANGE;   /* R500: slots 0-1023 (Mesa R500_VS_MAX_ALU); one program up to PT_R2_SHADER_WORDS (256 instructions) */
        r=optics_r300_read(s,0x22dc,&out->flow,&out->flow_source);if(r!=OPTICS_STATE_OK)return r;
        for(unsigned i=first*4;i<(last+1)*4;i++) {
            if(!s->pvs_source[i])return OPTICS_STATE_UNKNOWN;
            out->words[out->count]=s->pvs[i];out->source[out->count++]=s->pvs_source[i];
        }
        if(out->flow) {   /* flow control: OPC and slot 0 follow the instructions (pt_r2_shader_decode) */
            out->words[out->count]=out->flow;out->source[out->count++]=out->flow_source;
            const uint32_t fc[]={0x2500,0x2504,0x2290};
            for(unsigned i=0;i<3;i++)if((r=append_reg(s,out,fc[i]))!=OPTICS_STATE_OK)return r;
        }
        out->generation=s->pvs_generation;return OPTICS_STATE_OK;
    }
    return OPTICS_STATE_UNSUPPORTED;
}
int optics_r300_memory_window(uint32_t location,uint64_t *base,uint64_t *length) {
    if(!base||!length)return 0;uint64_t start=(uint64_t)(location&65535)<<16,end=((uint64_t)(location>>16)+1)<<16;
    if(end<=start)return 0;*base=start;*length=end-start;return 1;
}
uint64_t optics_r300_generation(const OpticsR300State *s,PtR2ShaderStage stage) {
    return !s?0:stage==PT_R2_SHADER_US?s->us_generation:s->pvs_generation;
}
/* One PVS memory vector (instruction or constant slot); every word must have been observed. */
OpticsStateResult optics_r300_pvs_vector(const OpticsR300State *s,unsigned vector,uint32_t out[4]) {
    if(!s||!out||vector>=PVS_WORDS/4)return OPTICS_STATE_RANGE;
    for(unsigned c=0;c<4;c++){if(!s->pvs_source[vector*4+c])return OPTICS_STATE_UNKNOWN;out[c]=s->pvs[vector*4+c];}
    return OPTICS_STATE_OK;
}

OpticsStateResult optics_r500_us_constant(const OpticsR300State *s,unsigned i,uint32_t out[4]) {
    if(!s||!out||i>=256)return OPTICS_STATE_RANGE;
    for(unsigned c=0;c<4;c++){if(!s->us5_const_source[i*4+c])return OPTICS_STATE_UNKNOWN;out[c]=s->us5_const[i*4+c];}
    return OPTICS_STATE_OK;
}
