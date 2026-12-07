/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The evergreen device's draws (eg/ati-evergreen-metal.h EgMetalDraw) on this executor. Included inside struct Exec
 * (frontend_metal.mm): colour targets are owned surfaces in their own Metal pixel format (Surface.pf; the guest's bytes
 * imported and exported unconverted), textures come from owned surfaces (a view of the same format) or from VRAM
 * through the texture cache, depth is GPU-only storage per DB_Z_WRITE_BASE, and the program is the evergreen
 * translator's MSL source (renderer drawExternal).  System-memory sources arrive as host pointers (eg_exec.c). */
struct EgFmt { MTLPixelFormat pf; uint8_t bpp; };
static EgFmt eg_fmt(int f) {
    switch(f) {
    case EGM_BGRA8: return {MTLPixelFormatBGRA8Unorm,4};
    case EGM_RGBA8: return {MTLPixelFormatRGBA8Unorm,4};
    case EGM_R16: return {MTLPixelFormatR16Unorm,2};
    case EGM_R8: return {MTLPixelFormatR8Unorm,1};
    case EGM_RG8: return {MTLPixelFormatRG8Unorm,2};
    case EGM_B5G6R5: return {MTLPixelFormatB5G6R5Unorm,2};
    case EGM_R32F: return {MTLPixelFormatR32Float,4};
    case EGM_RGBA32F: return {MTLPixelFormatRGBA32Float,16};
    case EGM_R32UI: return {MTLPixelFormatR32Uint,4};
    case EGM_RGBA32UI: return {MTLPixelFormatRGBA32Uint,16};
    case EGM_R8UI: return {MTLPixelFormatR8Uint,1};
    case EGM_RGBA16F: return {MTLPixelFormatRGBA16Float,8};
    case EGM_NONE: return {MTLPixelFormatR8Unorm,1};
    }
    return {MTLPixelFormatInvalid,0};
}
std::unordered_map<uint64_t,PtR2Depth *> eg_depths;           /* by DB_Z_WRITE_BASE */
std::unordered_map<uint64_t,PtR2Target *> eg_dummies;         /* depth-only draws: an R8 target per size, never exported */
std::unordered_map<uint64_t,NSString *> eg_sources;           /* MSL with the integer-format defines, by key and integer mask */
uint64_t eg_draws=0,eg_imports=0,eg_views=0,eg_uploads=0,eg_hits=0;
Surface *eg_find(uint64_t off,uint32_t W,uint32_t H,uint32_t pf) {
    for(auto &s:owned) if(s.pf==pf && s.gpu==off && s.width==W && s.height>=H) return &s;
    return nullptr;
}
/* A guest colour buffer in its own format becomes GPU-owned: its bytes, unconverted, into a new native target. */
Surface *eg_import(uint64_t off,uint32_t W,uint32_t H,EgFmt f,const char **why,int *code) {
    NSError *e=nil; size_t row=(size_t)W*f.bpp; uint64_t start,last;
    if(!optics_frontend_vram_offset(dev,off,&start) || !optics_frontend_vram_offset(dev,off+row*H-1,&last)){*code=fail(why,"colour target outside VRAM",nil);return nullptr;}
    if(materialize(start&~UINT64_C(4095),(start+row*H+4095)&~UINT64_C(4095),1)){*code=failhard(why,"export before a colour import",nil);return nullptr;}
    std::vector<uint8_t> rows(row*H);
    busy=true; int ok=optics_frontend_gpu_read(dev,off,rows.data(),rows.size()); busy=false;
    if(!ok){*code=fail(why,"colour target outside GPU memory",nil);return nullptr;}
    PtR2Target *target=owner.on([&]{return [renderer targetWidth:W height:H pixelFormat:f.pf bytesPerPixel:f.bpp error:&e];});
    if(!target && e.code==2) {   /* resident budget: drop decoded textures and other owned surfaces, retry */
        e=nil; drop_cache();
        while(!owned.empty()){ if(!write_back(owned.front())){*code=failhard(why,"export for resident budget",nil);return nullptr;} forget(owned.front()); owned.erase(owned.begin()); }
        NSError *c=nil; commit(&c); if(!drain()){*code=failhard(why,"GPU batch",nil);return nullptr;}
        target=owner.on([&]{return [renderer targetWidth:W height:H pixelFormat:f.pf bytesPerPixel:f.bpp error:&e];});
    }
    if(!target || !retry([&]{return owner.on([&]{return [renderer loadRaw:target bytes:rows.data() rowBytes:row error:&e];});},&e)){*code=failhard(why,"native target import",e);return nullptr;}
    if(owned.size()>=16){ if(!write_back(owned.front())){*code=failhard(why,"export of an evicted surface",nil);return nullptr;} forget(owned.front()); owned.erase(owned.begin()); }
    Surface s={start,start+row*H,off,W,H,target,false,0,nil,0,next_version++,PtR2IoToken{},PtR2IoToken{},nil,f.bpp,0,0}; s.pf=(uint32_t)f.pf;
    if(!watch(s.watch,s.start,s.end-s.start)){*code=failhard(why,"VRAM watch of an imported surface",nil);return nullptr;}
    owned.push_back(s); stats_imports++; eg_imports++;
    return &owned.back();
}
static PtR2SamplerDesc eg_sampler(uint32_t w,uint32_t w1,int unnorm,unsigned levels) {
    /* SQ_TEX_SAMPLER_WORD0: CLAMP_X/Y/Z [2:0][5:3][8:6], XY_MAG_FILTER [10:9], XY_MIN_FILTER [12:11], MIP_FILTER [16:15];
     * WORD1 MIN_LOD [11:0], MAX_LOD [23:12] as lod x 256 (Mesa evergreend.h, evergreen_state.c S_FIXED(lod, 8)) */
    auto am=[](uint32_t v)->uint8_t { switch(v){ case 0: return MTLSamplerAddressModeRepeat; case 1: return MTLSamplerAddressModeMirrorRepeat;
        case 3: return MTLSamplerAddressModeMirrorClampToEdge; case 4: case 5: case 6: case 7: return MTLSamplerAddressModeClampToZero; }
        return MTLSamplerAddressModeClampToEdge; };
    PtR2SamplerDesc d={}; d.address[0]=am(w&7); d.address[1]=am(w>>3&7); d.address[2]=am(w>>6&7);
    d.mag=(uint8_t)(w>>9&1); d.min=(uint8_t)(w>>11&1); d.normalized=!unnorm;
    if(unnorm) for(int i=0;i<3;i++) if(d.address[i]!=MTLSamplerAddressModeClampToZero) d.address[i]=MTLSamplerAddressModeClampToEdge;
    if(levels>1){ d.mip=(w>>15&3)==2?2:1; d.lodMin=std::min((w1&0xfff)/256.0f,(float)(levels-1)); d.lodMax=std::max(d.lodMin,std::min((w1>>12&0xfff)/256.0f,(float)(levels-1))); }
    return d;
}
/* One texture of an evergreen draw. target: the draw's colour surface (a texture over it is a feedback loop). */
PtR2Texture *eg_texture(const EgMetalSurface *t,const Surface *target,const char **why,int *code) {
    NSError *e=nil; EgFmt f=eg_fmt(t->fmt);
    if(!f.bpp || t->fmt==EGM_NONE){*code=fail(why,"texture format",nil);return nil;}
    if(!t->w || !t->h || t->pitch<t->w*f.bpp){*code=fail(why,"texture size or pitch",nil);return nil;}
    size_t n0=(size_t)t->pitch*(t->h-1)+(size_t)t->w*f.bpp;
    if(t->host) {   /* system memory (eg_exec.c resolved gram/hostbuf to host): this draw's bytes, level 0 */
        PtR2Levels lv={}; lv.levels=1; lv.offset[0]=0; lv.row[0]=t->pitch;
        PtR2Texture *x=retry([&]{return owner.on([&]{return [renderer textureWidth:t->w height:t->h pixelFormat:f.pf bytesPerPixel:f.bpp levels:&lv bytes:t->host length:n0 error:&e];});},&e);
        if(!x){*code=failhard(why,"system-memory texture upload",e);return nil;}
        eg_uploads++; return x;
    }
    uint64_t to; if(!optics_frontend_vram_offset(dev,t->off,&to) || !optics_frontend_vram_offset(dev,t->off+n0-1,&to)){*code=fail(why,"texture outside VRAM",nil);return nil;}
    to=t->off;
    unsigned levels=t->nlev>1?std::min(t->nlev,13u):1;
    uint64_t nm=levels>1?egm_mip_bytes(t->lw,t->lh,levels,f.bpp):0;
    if(target && to<target->end && target->start<to+n0){*code=fail(why,"colour target is the sampled texture (feedback loop)",nil);return nil;}
    /* a GPU-owned surface of this format sampled whole: a view of its target, no readback */
    if(levels==1) for(auto &s:owned) if(s.pf==(uint32_t)f.pf && s.gpu==to && (uint64_t)s.width*s.bpp==t->pitch && s.width==t->w && s.height==t->h) {
        if(!s.view || s.view_key!=0xE6){ Surface *q=&s; s.view=owner.on([&]{return [renderer viewRaw:q->target error:&e];}); s.view_key=0xE6; }
        if(s.view){ eg_views++; stats_texture_hits++; return s.view; }
    }
    if(materialize(to,to+n0,0) || (nm && materialize(t->mip_off,t->mip_off+nm,0))){*code=failhard(why,"export of a sampled surface",nil);return nil;}
    TexKey tk={}; uint32_t key[10]={(uint32_t)to,t->w,t->h,t->pitch,0xE600u|(uint32_t)t->fmt,levels,(uint32_t)t->mip_off,(uint32_t)(t->mip_off>>32),t->lw|t->lh<<16,(uint32_t)(to>>32)};
    memcpy(tk.k,key,sizeof key);
     int nocache=(int)optics_opt(OPT_EG_NOCACHE);   /* instrument (temporary) */
    auto hit=nocache?cache_index.end():cache_index.find(tk); if(hit!=cache_index.end()){ eg_hits++; stats_texture_hits++; return hit->second; }
    /* level 0 at pitch, then levels 1.. from mip_off as Apple's driver lays them out (EgMetalSurface.mip_off) */
    std::vector<uint8_t> bytes(n0+nm); PtR2Levels lv={}; lv.levels=levels; lv.offset[0]=0; lv.row[0]=t->pitch;
    busy=true; int ok=optics_frontend_gpu_read(dev,to,bytes.data(),n0) && (!nm || optics_frontend_gpu_read(dev,t->mip_off,bytes.data()+n0,nm)); busy=false;
    if(!ok){*code=fail(why,"texture outside GPU memory",nil);return nil;}
    size_t o=n0;
    for(unsigned l=1;l<levels;l++){ uint32_t w=std::max(1u,t->lw>>l),h=std::max(1u,t->lh>>l),pw=8,ph=8; while(pw<w)pw<<=1; while(ph<h)ph<<=1;
        lv.offset[l]=o; lv.row[l]=(size_t)pw*f.bpp; o+=(size_t)pw*ph*f.bpp; }
    /* the mip chain is declared at lw x lh; level 0 is cut to the rows that exist (w x h) */
    uint32_t W=levels>1?t->lw:t->w,H=levels>1?t->lh:t->h;
    if(levels>1 && (W>t->w || H>t->h)) { W=t->w; H=t->h; levels=1; lv.levels=1; }
    PtR2Texture *x=retry([&]{return owner.on([&]{return [renderer textureWidth:W height:H pixelFormat:f.pf bytesPerPixel:f.bpp levels:&lv bytes:bytes.data() length:bytes.size() error:&e];});},&e);
    if(!x){*code=failhard(why,"texture upload",e);return nil;}
    stats_texture_uploads++; eg_uploads++;
    uint64_t lo=to,hi=to+n0; if(nm){ lo=std::min(lo,t->mip_off); hi=std::max(hi,t->mip_off+nm); }
    if(!nocache && hi-lo<=(64ull<<20)) {   /* kept while its source pages are watched: a CPU write drops it */
        while(!cache.empty() && (cache.size()>=CACHE_ENTRIES || cache_bytes+(hi-lo)>CACHE_LIMIT)) uncache(0);
        Cached c; c.start=lo; c.end=hi; memcpy(c.key,key,sizeof key); c.texture=x; c.watch=PtR2IoToken{};
        if(watch(c.watch,c.start,hi-lo)){ cache.push_back(c); cache_adds++; cache_index[tk]=x; cache_bytes+=hi-lo; cache_lo=std::min(cache_lo,c.start); cache_hi=std::max(cache_hi,c.end); }
    }
    return x;
}
PtR2Depth *eg_depth(uint64_t key,uint32_t w,uint32_t h,const char **why,int *code) {
    NSError *e=nil; auto it=eg_depths.find(key);
    if(it!=eg_depths.end() && it->second.width>=w && it->second.height>=h) return it->second;
    if(it!=eg_depths.end()){ w=std::max(w,it->second.width); h=std::max(h,it->second.height); unbind(it->second); }
    PtR2Depth *z=retry([&]{return owner.on([&]{return [renderer depthWidth:w height:h error:&e];});},&e);
    if(!z){*code=failhard(why,"depth storage",e);return nil;}
    eg_depths[key]=z; return z;
}
int eg_clear_depth(uint64_t key,uint32_t w,uint32_t h,float value) {
    NSError *e=nil; const char *why=nullptr; int code=0;
    if(broken || !ensure(&e)) return -1;
    PtR2Depth *z=eg_depth(key,w,h,&why,&code); if(!z) return -1;
    return retry([&]{return owner.on([&]{return [renderer clearDepth:z mask:2 depth:std::min(1.0,std::max(0.0,(double)value)) stencil:0 error:&e];});},&e)?0:-1;
}
int draw_eg(const EgMetalDraw *d,char *why,size_t why_len) {
    const char *w=nullptr; int r=draw_eg1(d,&w);
    if(r!=OPTICS_EXEC_DONE && why && why_len) snprintf(why,why_len,"%s",w?w:"refused");
    return r;
}
int draw_eg1(const EgMetalDraw *d,const char **why) {
    NSError *e=nil; int code=OPTICS_EXEC_REFUSED;
    if(broken) return failhard(why,"executor after a GPU failure",nil);
    if(!ensure(&e)) return fail(why,"Metal renderer unavailable",e);
    if(d->rt.host || d->rt_host) return fail(why,"render target in system memory",nil);
    if(d->vb_vram || d->pvb_vram || d->ix_vram) return fail(why,"fetch buffers read in place (gather them)",nil);
    if(!d->msl || !d->nverts) return fail(why,"no program or vertices",nil);
    EgFmt f=eg_fmt(d->rt.fmt); if(!f.bpp) return fail(why,"colour target format",nil);
    if(!d->rt.w || !d->rt.h || d->rt.pitch%f.bpp) return fail(why,"colour target size or pitch",nil);
    uint32_t W=d->rt.pitch/f.bpp,H=d->rt.h; if(W<d->rt.w || W>16384 || H>16384) return fail(why,"colour target size",nil);
    PtR2Target *target=nil; Surface *surface=nullptr;
    if(d->rt.fmt==EGM_NONE) {   /* depth only: nothing is written to colour */
        uint64_t k=(uint64_t)d->rt.w<<32|d->rt.h; auto it=eg_dummies.find(k);
        if(it!=eg_dummies.end()) target=it->second;
        else { target=owner.on([&]{return [renderer targetWidth:d->rt.w height:d->rt.h pixelFormat:MTLPixelFormatR8Unorm bytesPerPixel:1 error:&e];});
            if(!target || !retry([&]{return owner.on([&]{return [renderer clear:target mask:7 color:MTLClearColorMake(0,0,0,0) depth:1 stencil:0 error:&e];});},&e)) return failhard(why,"depth-only target",e);
            eg_dummies[k]=target; }
        W=d->rt.w;
    } else {
        surface=eg_find(d->rt.off,W,H,(uint32_t)f.pf);
        if(!surface && !(surface=eg_import(d->rt.off,W,H,f,why,&code))) return code;
    }
    /* textures (an export inside may move `owned`: the target is found again after them) */
    uint64_t soff=surface?surface->gpu:0; Surface snap_surface=surface?*surface:Surface{};
    NSMutableArray *ft=[NSMutableArray arrayWithCapacity:d->ntex],*vt=[NSMutableArray arrayWithCapacity:d->nvtex];
    PtR2SamplerDesc fs[EGX_MAX_TEX]={},vs[EGX_MAX_TEX]={};
    for(int i=0;i<d->ntex && i<EGX_MAX_TEX;i++) {
        PtR2Texture *x=eg_texture(&d->tex[i],surface?&snap_surface:nullptr,why,&code); if(!x) return code;
        [ft addObject:x]; unsigned lv=d->tex[i].nlev>1?std::min(d->tex[i].nlev,13u):1;
        fs[i]=eg_sampler(d->samp[i],d->samp1[i],d->unnorm[i],lv);
    }
    for(int i=0;i<d->nvtex && i<EGX_MAX_TEX;i++) {
        PtR2Texture *x=eg_texture(&d->vtex[i],surface?&snap_surface:nullptr,why,&code); if(!x) return code;
        [vt addObject:x]; vs[i]=eg_sampler(d->vsamp[i],0,d->vunnorm[i],1);
    }
    if(surface){ surface=eg_find(soff,W,H,(uint32_t)f.pf); if(!surface) return failhard(why,"colour target lost to a texture export",nil); target=surface->target; }
    /* depth/stencil storage per DB_Z_WRITE_BASE (GPU-only), bound for this target's passes */
    PtR2Depth *z=nil;
    if(d->zkey){ z=eg_depth(d->zkey,std::max(W,d->zw),std::max(H,d->zh),why,&code); if(!z) return code; }
    if(surface) { if(surface->bound!=z){ if(!owner.on([&]{return [renderer target:target depth:z error:&e];})) return failhard(why,"depth binding",e); surface->bound=z; } }
    else if(!owner.on([&]{return [renderer target:target depth:z error:&e];})) return failhard(why,"depth binding",e);
    /* program: the translator's MSL with the integer-format defines (EG_OUT / EG_TEXn) */
    int is_int=egm_is_int(d->rt.fmt); uint32_t imask=is_int?1:0;
    for(int i=0;i<d->ntex;i++) imask|=egm_is_int(d->tex[i].fmt)?2u<<i:0;
    /* the translation also depends on the logic-op code (ati-evergreen-stub.c: same program bytes, distinct variants;
     * the old executor keyed its pipelines on rop too) */
    uint64_t sk=d->key?(d->key*1000003u^imask)*31u+(uint64_t)(uint32_t)d->rop:0; NSString *src=sk?eg_sources[sk]:nil;
    if(!src) {
        NSMutableString *m=[NSMutableString string];
        if(imask&1) [m appendString:@"#define EG_OUT uint4\n#define EG_RET(v) as_type<uint4>(v)\n"];
        for(int i=0;i<d->ntex;i++) if(imask&(2u<<i)) [m appendFormat:@"#define EG_TEX%d texture2d<uint>\n#define EG_SMP%d(t, s, c, d, m, v) egt_u(t, c, d, %s)\n",i,i,d->unnorm[i]?"true":"false"];
        [m appendString:@(d->msl)]; src=m;
        if(sk && eg_sources.size()<8192) eg_sources[sk]=src;
    }
    /* pipeline state: CB_BLEND0_CONTROL (Mesa evergreend.h S_028780_*), a logic op or an integer target blends nothing */
    PtR2ExternalState st={};
    st.colorMask=d->rt.fmt==EGM_NONE?0:(uint8_t)(d->write_mask&15);
    if((d->blend>>30&1) && !d->rop && !is_int && d->rt.fmt!=EGM_NONE) {
        auto bf=[](uint32_t v)->int { switch(v){ case 0: return MTLBlendFactorZero; case 1: return MTLBlendFactorOne; case 2: return MTLBlendFactorSourceColor;
            case 3: return MTLBlendFactorOneMinusSourceColor; case 4: return MTLBlendFactorSourceAlpha; case 5: return MTLBlendFactorOneMinusSourceAlpha;
            case 6: return MTLBlendFactorDestinationAlpha; case 7: return MTLBlendFactorOneMinusDestinationAlpha; case 8: return MTLBlendFactorDestinationColor;
            case 9: return MTLBlendFactorOneMinusDestinationColor; case 10: return MTLBlendFactorSourceAlphaSaturated; case 11: return MTLBlendFactorSourceAlpha;
            case 12: return MTLBlendFactorOneMinusSourceAlpha; case 13: return MTLBlendFactorBlendColor; case 14: return MTLBlendFactorOneMinusBlendColor;
            case 15: return MTLBlendFactorBlendAlpha; case 16: return MTLBlendFactorOneMinusBlendAlpha; } return -1; };
        auto bo=[](uint32_t v)->uint32_t { switch(v){ case 1: return MTLBlendOperationSubtract; case 2: return MTLBlendOperationMin; case 3: return MTLBlendOperationMax;
            case 4: return MTLBlendOperationReverseSubtract; } return MTLBlendOperationAdd; };
        int sep=d->blend>>29&1; uint32_t fc[4]={d->blend&0x1f,d->blend>>8&0x1f,sep?d->blend>>16&0x1f:d->blend&0x1f,sep?d->blend>>24&0x1f:d->blend>>8&0x1f};
        int m[4]; for(int i=0;i<4;i++){ m[i]=bf(fc[i]); if(m[i]<0) return fail(why,"blend factor not modelled (dual source)",nil); }
        uint32_t op=bo(d->blend>>5&7),aop=sep?bo(d->blend>>21&7):op;
        st.blendState=1u<<31|(uint32_t)m[0]|(uint32_t)m[1]<<4|op<<8|(uint32_t)m[2]<<12|(uint32_t)m[3]<<16|aop<<20;
    }
    for(int i=0;i<4;i++) st.blendColor[i]=d->blend_color[i];
    st.cull=!(d->cull&3)||(d->cull&3)==3?0:(d->cull&1)?1:2; st.frontCCW=!(d->cull&4); st.lines=d->lines?1:0;
    if(d->zkey) {   /* DB_DEPTH_CONTROL ZFUNC and the stencil ops share Metal's enum order */
        st.depthCompare=d->ztest?(uint8_t)(d->zfunc&7):7; st.depthWrite=d->zwrite?1:0; st.stencilEnable=1;
        st.stencilFront={(uint8_t)(d->st_ctl&7),(uint8_t)(d->st_ctl>>4&7),(uint8_t)(d->st_ctl>>12&7),(uint8_t)(d->st_ctl>>8&7)};
        st.stencilBack={(uint8_t)(d->st_ctl>>28&7),(uint8_t)(d->st_ctl>>16&7),(uint8_t)(d->st_ctl>>24&7),(uint8_t)(d->st_ctl>>20&7)};
        st.stencilReadMask[0]=(uint8_t)(d->st_refmask>>8); st.stencilWriteMask[0]=(uint8_t)(d->st_refmask>>16); st.stencilReference[0]=(uint8_t)d->st_refmask;
        st.stencilReadMask[1]=(uint8_t)(d->st_refmask_bf>>8); st.stencilWriteMask[1]=(uint8_t)(d->st_refmask_bf>>16); st.stencilReference[1]=(uint8_t)d->st_refmask_bf;
    } else st.depthCompare=7;
    /* the scissor inside the declared target (rt.w x rt.h); the translator maps window coordinates over va.target */
    uint32_t rw=d->rt.w,rh=d->rt.h,sx=std::min(d->scissor[0],rw),sy=std::min(d->scissor[1],rh);
    uint32_t sw=std::min(d->scissor[2],rw-sx),sh=std::min(d->scissor[3],rh-sy);
    if(!sw || !sh) return OPTICS_EXEC_DONE;   /* nothing covered */
    st.viewport[0]=(float)rw; st.viewport[1]=(float)rh;
    static const float zero4[4]={0,0,0,0};
    auto bytes=[&](const void *p,size_t n)->PtR2Bytes { return p&&n?PtR2Bytes{p,n}:PtR2Bytes{zero4,16}; };
    EgxVArgs va=d->va;
    auto encode=[&](const EgxVArgs &v,uint32_t x,uint32_t y,uint32_t w,uint32_t h)->bool {
        PtR2Bytes vb[7]={bytes(d->cf,512*16),bytes(d->kcv,d->kcv_len),bytes(d->vb,d->vb_len),bytes(&v,sizeof v),bytes(d->ix,d->ix_len),bytes(d->vtsw,sizeof d->vtsw),bytes(d->vtdim,sizeof d->vtdim)};
        PtR2Bytes fb[7]={bytes(d->cf,512*16),bytes(d->kcp,d->kcp_len),bytes(d->tsw,sizeof d->tsw),bytes(d->osw,sizeof d->osw),bytes(d->pvb,d->pvb_len),bytes(&d->pva,sizeof d->pva),bytes(d->tdim,sizeof d->tdim)};
        PtR2ExternalState s=st; s.scissor[0]=x; s.scissor[1]=y; s.scissor[2]=w; s.scissor[3]=h;
        return retry([&]{return owner.on([&]{return [renderer drawExternal:src key:sk target:target vertexCount:d->nverts vertexBuffers:vb count:7 fragmentBuffers:fb count:7
            vertexTextures:vt vertexSamplers:vs fragmentTextures:ft fragmentSamplers:fs state:s error:&e];});},&e);
    };
    if(!d->xshift) { if(!encode(va,sx,sy,sw,sh)) return failhard(why,"external draw",e); }
    else {   /* a linear target starting xshift pixels into its first row: the draw moved right, what passes the row's end on the next row */
        uint32_t x0=sx+d->xshift,x1=sx+sw+d->xshift;
        va.voff[0]+=(float)d->xshift;
        if(x0<W && !encode(va,x0,sy,std::min(x1,W)-x0,sh)) return failhard(why,"external draw",e);
        if(x1>W && sy+sh<H) { uint32_t w0=x0>W?x0-W:0,w1=std::min(x1-W,W); va.voff[0]-=(float)W; va.voff[1]+=1.0f;
            if(w1>w0 && !encode(va,w0,sy+1,w1-w0,std::min(sh,H-sy-1))) return failhard(why,"external draw",e); }
    }
    if(surface) {
        if(!touch(*surface)) return failhard(why,"VRAM ownership",nil);
        if(surface->cached_seen!=cache_adds){ invalidate(surface->start,surface->end); surface->cached_seen=cache_adds; }
    }
    stats_draws++; eg_draws++; since_commit++;
    return OPTICS_EXEC_DONE;
}
