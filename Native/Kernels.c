#include "Glass.h"
#include <arm_neon.h>
#include <Accelerate/Accelerate.h>
#include <dispatch/dispatch.h>
#include <sys/param.h>
#include <libdeflate.h>
#include <blosc.h>
#include <zstd.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

bool glass_decompress(const char *codec, const void *src, size_t len, void *dst, size_t cap, size_t *written) {
    if (!src || !len || !dst || !cap || !written) return false;
    if (!strcmp(codec,"blosc")) {
        size_t needed=0;
        if (blosc_cbuffer_validate(src,len,&needed)<0 || needed>cap) return false;
        int n=blosc_decompress_ctx(src,dst,cap,1);
        if (n<=0) return false;
        *written=n; return needed==*written;
    }
    if (!strcmp(codec,"zstd")) {
        *written=ZSTD_decompress(dst,cap,src,len);
        return !ZSTD_isError(*written);
    }
    if (!strcmp(codec,"gzip") || !strcmp(codec,"zlib")) {
        struct libdeflate_decompressor *d=libdeflate_alloc_decompressor();
        if (!d) return false;
        int result=strcmp(codec,"gzip")==0 ? libdeflate_gzip_decompress(d,src,len,dst,cap,written) :
                                            libdeflate_zlib_decompress(d,src,len,dst,cap,written);
        libdeflate_free_decompressor(d);
        return result==LIBDEFLATE_SUCCESS;
    }
    return false;
}

static inline size_t lanes(size_t n) {
    return MIN((size_t)10,1+n/32768);
}
static inline void distribute(size_t n, void (^block)(size_t,size_t,size_t)) {
    size_t jobs=lanes(n);
    if (jobs==1) { block(0,n,0); return; }
    dispatch_apply(jobs,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t i){
        block(n*i/jobs,n*(i+1)/jobs,i);
    });
}

void glass_sums(const float *values,const float *classes,const uint8_t *mask,
                size_t n,int nclass,double *sums,int32_t *nonzero,int32_t *valid) {
    struct Bucket { double sum; int32_t nz,count; };
    size_t stride=nclass+8;
    struct Bucket *data=calloc(lanes(n)*stride,sizeof(*data));
    if(!data) return;
    distribute(n,^(size_t lo,size_t hi,size_t lane) {
        struct Bucket *b=data+lane*stride;
        for(size_t i=lo;i<hi;i++) {
            if(mask && !mask[i]) continue;
            float c=classes[i],x=values[i];
            if(c>=0 && c<nclass && isfinite(x)) {
                b[(int)c].sum+=x;b[(int)c].nz+=x!=0;b[(int)c].count++;
            }
        }
    });
    for(size_t lane=0;lane<lanes(n);lane++) for(int j=0;j<nclass;j++) {
        struct Bucket b=data[lane*stride+j];
        sums[j]+=b.sum;nonzero[j]+=b.nz;valid[j]+=b.count;
    }
    free(data);
}

// CSR chunks cover integral rows. Sum duplicates, preserve unsorted inputs.
void glass_gather_column(const int64_t *p, size_t rows, int64_t offset, const int32_t *indices,
                         const float *data, int32_t column, float *dest) {
    distribute(rows,^(size_t lo,size_t hi,size_t lane){
        for (size_t i=lo; i<hi; i++) {
            int64_t a=p[i]-offset,b=p[i+1]-offset;
            float sum=0;
            for (; a+4<=b; a+=4) {
                uint32x4_t hit=vceqq_s32(vld1q_s32(indices+a),vdupq_n_s32(column));
                if (vmaxvq_u32(hit))
                    sum+=vaddvq_f32(vbslq_f32(hit,vld1q_f32(data+a),vdupq_n_f32(0)));
            }
            for (;a<b;a++) if (indices[a]==column) sum+=data[a];
            dest[i]=sum;
        }
    });
}

void glass_gather_rows(const int64_t *p, size_t rows, int64_t offset, const int32_t *indices,
                       const float *data, const int32_t *lookup, size_t features, float **dest) {
    distribute(rows,^(size_t lo,size_t hi,size_t lane){
        for (size_t i=lo;i<hi;i++) {
            for (int64_t j=p[i]-offset;j<p[i+1]-offset;j++) {
                int32_t col=indices[j];
                if ((size_t)col>=features) continue;
                int32_t k=lookup[col];
                if (k>=0) dest[k][i]+=data[j];
            }
        }
    });
}

static inline GlassBounds empty_bounds(void) { return (GlassBounds){INFINITY,INFINITY,-INFINITY,-INFINITY}; }
static inline void include(GlassBounds *a,GlassBounds b) {
    a->x0=fminf(a->x0,b.x0); a->y0=fminf(a->y0,b.y0);
    a->x1=fmaxf(a->x1,b.x1); a->y1=fmaxf(a->y1,b.y1);
}
GlassBounds glass_bounds(const float *xy, size_t n) {
    GlassBounds boxes[10],*b=boxes;
    distribute(n,^(size_t lo,size_t hi,size_t k){
        float32x4_t lx=vdupq_n_f32(INFINITY),ly=lx,hx=vdupq_n_f32(-INFINITY),hy=hx;
        for (;lo+4<=hi;lo+=4) {
            float32x4x2_t p=vld2q_f32(xy+2*lo);
            uint32x4_t valid=vcltq_f32(vmaxq_f32(vabsq_f32(p.val[0]),vabsq_f32(p.val[1])),vdupq_n_f32(1e30f));
            lx=vbslq_f32(valid,vminq_f32(p.val[0],lx),lx); hx=vbslq_f32(valid,vmaxq_f32(p.val[0],hx),hx);
            ly=vbslq_f32(valid,vminq_f32(p.val[1],ly),ly); hy=vbslq_f32(valid,vmaxq_f32(p.val[1],hy),hy);
        }
        GlassBounds t={vminvq_f32(lx),vminvq_f32(ly),vmaxvq_f32(hx),vmaxvq_f32(hy)};
        for (;lo<hi;lo++) {
            float x=xy[2*lo],y=xy[2*lo+1];
            if (fabsf(x)<1e30f && fabsf(y)<1e30f) include(&t,(GlassBounds){x,y,x,y});
        }
        b[k]=t;
    });
    GlassBounds out=empty_bounds();
    for (size_t i=0;i<lanes(n);i++) include(&out,boxes[i]);
    return out;
}

int64_t glass_pick(const float *xy, size_t n, float x, float y, float radius, const float *values,
                   int focus, const uint8_t *mask) {
    struct Hit { float distance; int64_t point; } hits[10],*slot=hits;
    distribute(n,^(size_t lo,size_t hi,size_t k){
        struct Hit best={radius*radius,-1};
        for (size_t i=lo;i<hi;i++) {
            float dx=xy[i*2]-x,dy=xy[i*2+1]-y;
            float d=dx*dx+dy*dy;
            if (d<best.distance && (focus<0 || values[i]==focus) && (!mask || mask[i]))
                best=(struct Hit){d,(int64_t)i};
        }
        slot[k]=best;
    });
    struct Hit best=hits[0];
    for (size_t i=1;i<lanes(n);i++) if (hits[i].distance<best.distance) best=hits[i];
    return best.point;
}

size_t glass_rect(const float *xy, size_t n, GlassBounds b, const float *values, int focus, uint8_t *mask) {
    size_t counts[10],*result=counts;
    distribute(n,^(size_t lo,size_t hi,size_t lane){
        size_t total=0;
        for (;lo+4<=hi;lo+=4) {
            float32x4x2_t p=vld2q_f32(xy+2*lo);
            uint32x4_t hit=vandq_u32(vandq_u32(vcgeq_f32(p.val[0],vdupq_n_f32(b.x0)),vcleq_f32(p.val[0],vdupq_n_f32(b.x1))),
                                    vandq_u32(vcgeq_f32(p.val[1],vdupq_n_f32(b.y0)),vcleq_f32(p.val[1],vdupq_n_f32(b.y1))));
            if (focus>=0) hit=vandq_u32(hit,vceqq_f32(vld1q_f32(values+lo),vdupq_n_f32(focus)));
            hit=vshrq_n_u32(hit,31);
            total+=vaddvq_u32(hit);
            uint8x8_t bits=vmovn_u16(vcombine_u16(vmovn_u32(hit),vdup_n_u16(0)));
            uint32_t result4=vget_lane_u32(vreinterpret_u32_u8(bits),0);
            memcpy(mask+lo,&result4,4);
        }
        for (;lo<hi;lo++) {
            float x=xy[lo*2],y=xy[lo*2+1];
            mask[lo]=x>=b.x0 && x<=b.x1 && y>=b.y0 && y<=b.y1 && (focus<0 || values[lo]==focus);
            total+=mask[lo];
        }
        result[lane]=total;
    });
    size_t total=0;
    for (size_t i=0;i<lanes(n);i++) total+=counts[i];
    return total;
}

// Index edges in horizontal bands once per gesture. A ray only needs the
// few edges that span its y coordinate. The even-odd test, vertex convention
// and input ordering are identical to the scalar version.
enum { bands=256 };
static inline unsigned band_for(float y,GlassBounds b,double scale) {
    double slot=((double)y-(double)b.y0)*scale;
    return slot<=0 ? 0 : slot>=bands-1 ? bands-1 : (unsigned)slot;
}
typedef struct {float x,y,x2,y2;} Edge;
typedef struct {size_t begin[bands+1]; Edge *edges;} BandIndex;
typedef struct {float32x4_t x,y,y2,dx,dy;} FourEdges;
static inline bool cross_four(const FourEdges *item,float x,float y) {
    float32x4_t v=vdupq_n_f32(y);
    uint32x4_t straddles=veorq_u32(vcgtq_f32(item->y,v),vcgtq_f32(item->y2,v));
    float32x4_t dist=vmulq_f32(item->dx,vsubq_f32(v,item->y));
    float32x4_t meet=vaddq_f32(vdivq_f32(dist,item->dy),item->x);
    return (vaddvq_u32(vandq_u32(straddles,vcltq_f32(vdupq_n_f32(x),meet)))&1u)!=0;
}
static BandIndex band_index(const float *path,size_t n,GlassBounds b,double scale) {
    BandIndex index={0};
    if (n<8 || n>100000 || !isfinite(scale)) return index;
    size_t bins[bands]={0};
    for (size_t j=0,k=n-1;j<n;k=j++) {
        float a=path[2*j+1],d=path[2*k+1];
        if (!isfinite(a) || !isfinite(d)) return index;
        if (a==d) continue;
        unsigned l=band_for(fminf(a,d),b,scale),h=band_for(fmaxf(a,d),b,scale);
        for (unsigned u=l;u<=h;u++) bins[u]++;
    }
    for (unsigned u=0;u<bands;u++) {
        index.begin[u+1]=index.begin[u]+bins[u];
        bins[u]=index.begin[u];
    }
    size_t entries=index.begin[bands];
    if (!entries || entries>2000000 || !(index.edges=malloc(entries*sizeof(Edge)))) return index;
    for (size_t j=0,k=n-1;j<n;k=j++) {
        float a=path[2*j+1],d=path[2*k+1];
        if (a==d) continue;
        unsigned l=band_for(fminf(a,d),b,scale),h=band_for(fmaxf(a,d),b,scale);
        for (unsigned u=l;u<=h;u++) index.edges[bins[u]++]=(Edge){path[2*j],a,path[2*k],d};
    }
    return index;
}
size_t glass_polygon(const float *xy, size_t n, const float *path, size_t vertices, GlassBounds b,
                     const float *values, int focus, uint8_t *mask) {
    if (vertices<3 || !(b.y1>b.y0) || !isfinite(b.y1) || !isfinite(b.y0)) {
        memset(mask,0,n); return 0;
    }
    if (!glass_rect(xy,n,b,values,focus,mask)) return 0;
    double scale=bands/((double)b.y1-b.y0);
    BandIndex index=band_index(path,vertices,b,scale);
    const size_t *begin=index.begin;
    const Edge *edges=index.edges;
    FourEdges items[bands],*blocks=items;
    if (edges) {
        for (unsigned u=0;u<bands;u++) {
            size_t length=begin[u+1]-begin[u];
            if (length>4) continue;
            float x[4]={0},y[4]={0},y2[4]={0},dx[4]={0},dy[4]={1,1,1,1};
            for (size_t j=0;j<length;j++) {
                Edge e=edges[begin[u]+j];
                x[j]=e.x;y[j]=e.y;y2[j]=e.y2;dx[j]=e.x2-e.x;dy[j]=e.y2-e.y;
            }
            blocks[u]=(FourEdges){vld1q_f32(x),vld1q_f32(y),vld1q_f32(y2),vld1q_f32(dx),vld1q_f32(dy)};
        }
    }
    size_t counts[10],*result=counts;
    distribute(n,^(size_t lo,size_t hi,size_t lane){
        size_t total=0;
        for (size_t i=lo;i<hi;i++) {
            if (!mask[i]) continue;
            float x=xy[i*2],y=xy[i*2+1];
            bool inside=false;
            if (edges) {
                unsigned band=band_for(y,b,scale);
                if (begin[band+1]-begin[band]<=4) inside=cross_four(&blocks[band],x,y);
                else for (size_t j=begin[band];j<begin[band+1];j++) {
                    Edge e=edges[j];
                    if ((e.y>y)!=(e.y2>y) && x<(e.x2-e.x)*(y-e.y)/(e.y2-e.y)+e.x) inside=!inside;
                }
            } else {
                for (size_t j=0,k=vertices-1;j<vertices;k=j++) {
                    float xj=path[2*j],yj=path[2*j+1],xk=path[2*k],yk=path[2*k+1];
                    if ((yj>y)!=(yk>y) && x<(xk-xj)*(y-yj)/(yk-yj)+xj) inside=!inside;
                }
            }
            mask[i]=inside;
            total+=inside;
        }
        result[lane]=total;
    });
    free(index.edges);
    size_t total=0;
    for (size_t i=0;i<lanes(n);i++) total+=counts[i];
    return total;
}

#include <arm_acle.h>
uint32_t glass_crc32c(const void *bytes, size_t length) {
    uint32_t crc=~0u;
    const uint8_t *p=bytes;
    while (length>=8) {
        uint64_t v; memcpy(&v,p,8);
        crc=__crc32cd(crc,v); length-=8; p+=8;
    }
    while (length--) crc=__crc32cb(crc,*p++);
    return ~crc;
}
size_t glass_unpacked_size(const char *codec, const void *src, size_t len) {
    if (!len || !src) return 0;
    size_t size=0;
    if (!strcmp(codec,"blosc")) return blosc_cbuffer_validate(src,len,&size)<0 ? 0:size;
    if (!strcmp(codec,"zstd")) {
        unsigned long long n=ZSTD_getFrameContentSize(src,len);
        if (n!=ZSTD_CONTENTSIZE_ERROR && n!=ZSTD_CONTENTSIZE_UNKNOWN) return (size_t)n;
    }
    return 0;
}

#include <zlib.h>
uint32_t glass_checksum(const void *p, size_t n) { return (uint32_t)crc32(0,p,(uInt)n); }

void glass_stats(float *values,const float *xy,const float *z,size_t n,size_t labels,
                 int64_t *counts,double *sumX,double *sumY,double *sumZ,int64_t *valid) {
    struct Bucket { double x,y,z; int64_t n,m; };
    size_t stride=labels+8;
    struct Bucket *data=calloc(lanes(n)*stride,sizeof(*data));
    if (!data) return;
    distribute(n,^(size_t lo,size_t hi,size_t k){
        struct Bucket *b=data+k*stride;
        for (size_t i=lo;i<hi;i++) {
            float v=values[i];
            size_t j=v>=0 && v<labels ? (size_t)v:labels;
            if (j==labels) values[i]=labels;
            b[j].n++;
            float x=xy[i*2],y=xy[i*2+1];
            if (isfinite(x) && isfinite(y) && (!z || isfinite(z[i]))) {
                b[j].x+=x;b[j].y+=y;if(z)b[j].z+=z[i];b[j].m++;
            }
        }
    });
    for (size_t k=0;k<lanes(n);k++) for (size_t j=0;j<=labels;j++) {
        struct Bucket b=data[k*stride+j];
        sumX[j]+=b.x;sumY[j]+=b.y;sumZ[j]+=b.z;counts[j]+=b.n;valid[j]+=b.m;
    }
    free(data);
}

#include <stdatomic.h>

bool glass_scatter(const int32_t *indices,const float *src,float *dest,size_t n,size_t cells) {
    __block atomic_bool ordered=true;
    distribute(n,^(size_t lo,size_t hi,size_t k){
        for (size_t i=lo;i<hi;i++) if ((size_t)indices[i]>=cells || (i && indices[i]<=indices[i-1])) {
            atomic_store(&ordered,false);break;
        }
    });
    if (atomic_load(&ordered)) {
        distribute(n,^(size_t lo,size_t hi,size_t k){
            for (size_t i=lo;i<hi;i++) dest[indices[i]]+=src[i];
        });
    } else {
        for (size_t i=0;i<n;i++) {
            if ((size_t)indices[i]>=cells) return false;
            dest[indices[i]]+=src[i];
        }
    }
    return true;
}

// Compute both extrema in a single pass. Missing and infinite values do
// not contribute, including in the unaligned tail of each worker's range.
void glass_range(const float *data, size_t n, float *low, float *high) {
    struct Range { float low, high; } ranges[10], *out=ranges;
    distribute(n, ^(size_t lo,size_t hi,size_t k){
        float32x4_t a=vdupq_n_f32(INFINITY), b=vdupq_n_f32(-INFINITY);
        for (;lo+4<=hi;lo+=4) {
            float32x4_t x=vld1q_f32(data+lo);
            uint32x4_t ok=vcltq_f32(vabsq_f32(x),vdupq_n_f32(INFINITY));
            a=vbslq_f32(ok,vminq_f32(a,x),a);
            b=vbslq_f32(ok,vmaxq_f32(b,x),b);
        }
        float l=vminvq_f32(a),h=vmaxvq_f32(b);
        for (;lo<hi;lo++) if (isfinite(data[lo])) {
            l=fminf(l,data[lo]);h=fmaxf(h,data[lo]);
        }
        out[k]=(struct Range){l,h};
    });
    float l=INFINITY,h=-INFINITY;
    for (size_t k=0;k<lanes(n);k++) {
        l=fminf(l,ranges[k].low); h=fmaxf(h,ranges[k].high);
    }
    *low=isfinite(l)?l:0; *high=isfinite(h)?h:0;
}

// Fast paths for common contiguous chunks or one column of a strided plane.
// Source offsets can be unaligned inside a v3 shard. Treat those as bytes.
#define COPY_INPUT(T, D) do { \
    const char *p=source; D *d=target; \
    if (srcStride==1 && dstStride==1) { \
        for (size_t i=0;i<count;i++) {T v;memcpy(&v,p+sizeof(T)*i,sizeof(T));d[i]=v;} \
    } else { \
        for (size_t i=0;i<count;i++) {T v;memcpy(&v,p+sizeof(T)*i*srcStride,sizeof(T));d[i*dstStride]=v;} \
    } \
    return true; \
} while (0)

bool glass_unpack_column(const void *source, size_t count, size_t srcStride,
                         int kind, void *target, size_t dstStride, int format) {
    if (format==GLASS_F32) {
        switch(kind) {
            case 1: COPY_INPUT(int8_t,float);
            case 2: COPY_INPUT(int16_t,float);
            case 4: COPY_INPUT(int32_t,float);
            case 8: COPY_INPUT(int64_t,float);
            case 11: COPY_INPUT(uint8_t,float);
            case 12: COPY_INPUT(uint16_t,float);
            case 14: COPY_INPUT(uint32_t,float);
            case 18: COPY_INPUT(uint64_t,float);
            case 22: COPY_INPUT(__fp16,float);
            case 24: COPY_INPUT(float,float);
            case 28: COPY_INPUT(double,float);
        }
    } else if (format==GLASS_I32) {
        switch(kind) {
            case 1: COPY_INPUT(int8_t,int32_t);
            case 2: COPY_INPUT(int16_t,int32_t);
            case 4: COPY_INPUT(int32_t,int32_t);
            case 11: COPY_INPUT(uint8_t,int32_t);
            case 12: COPY_INPUT(uint16_t,int32_t);
            case 8: {
                const char *p=source;
                int32_t *d=target;
                for (size_t i=0;i<count;i++) {
                    int64_t v;memcpy(&v,p+8*i*srcStride,8);
                    if (v<INT32_MIN || v>INT32_MAX) return false;
                    d[i*dstStride]=(int32_t)v;
                }
                return true;
            }
        }
    } else if (format==GLASS_I64) {
        switch(kind) {
            case 1: COPY_INPUT(int8_t,int64_t);
            case 2: COPY_INPUT(int16_t,int64_t);
            case 4: COPY_INPUT(int32_t,int64_t);
            case 8: COPY_INPUT(int64_t,int64_t);
            case 11: COPY_INPUT(uint8_t,int64_t);
            case 12: COPY_INPUT(uint16_t,int64_t);
            case 14: COPY_INPUT(uint32_t,int64_t);
        }
    }
    return false;
}
#undef COPY_INPUT

// Offsets delimit an uppercase symbol and accession for each feature.
// Bucket exact matches first, then prefixes, then infixes. Preserve source
// order within a bucket and avoid creating a Foundation string per keystroke.
static inline int rank_string(const uint8_t *p,size_t length,const uint8_t *q,size_t n) {
    if(n>length) return 3;
    if(!memcmp(p,q,n)) return n==length ? 0:1;
    if(n==length) return 3;
    const uint8_t *end=p+length-n+1;
    p++;
    while(p<end) {
        p=memchr(p,*q,end-p);
        if(!p) break;
        if(n==1 || !memcmp(p+1,q+1,n-1)) return 2;
        p++;
    }
    return 3;
}
size_t glass_search(const uint8_t *strings,const uint32_t *offsets,size_t count,
                    const uint8_t *query,size_t size,intptr_t *hits,uint8_t *ranks) {
    if(!size) return 0;
    size_t bins[10][4]={{0}},(*b)[4]=bins;
    distribute(count,^(size_t lo,size_t hi,size_t lane){
        for(size_t i=lo;i<hi;i++) {
            uint32_t x=offsets[i*2],y=offsets[i*2+1],z=offsets[i*2+2];
            int rank=rank_string(strings+x,y-x,query,size);
            if(rank>0 && z!=y) {
                int alt=rank_string(strings+y,z-y,query,size);
                if(alt<rank) rank=alt;
            }
            ranks[i]=rank;b[lane][rank]++;
        }
    });
    size_t total=0;
    for(int pass=0;pass<3;pass++) for(size_t k=0;k<lanes(count);k++) {
        size_t n=bins[k][pass];bins[k][pass]=total;total+=n;
    }
    distribute(count,^(size_t lo,size_t hi,size_t lane){
        for(size_t i=lo;i<hi;i++) if(ranks[i]<3) hits[b[lane][ranks[i]]++]=(intptr_t)i;
    });
    return total;
}

size_t glass_filter(const float *values,size_t n,float low,float high,
                    const uint8_t *allowed,size_t levels,uint8_t *result) {
    size_t totals[10],*parts=totals;
    distribute(n,^(size_t first,size_t last,size_t k){
        size_t total=0;
        if (!levels) {
            for(;first+4<=last;first+=4) {
                float32x4_t x=vld1q_f32(values+first);
                uint32x4_t hits=vandq_u32(vcgeq_f32(x,vdupq_n_f32(low)),vcleq_f32(x,vdupq_n_f32(high)));
                hits=vshrq_n_u32(hits,31);
                total+=vaddvq_u32(hits);
                uint32_t v=vget_lane_u32(vreinterpret_u32_u8(vmovn_u16(vcombine_u16(vmovn_u32(hits),vdup_n_u16(0)))),0);
                memcpy(result+first,&v,4);
            }
        }
        for(;first<last;first++) {
            float x=values[first];
            unsigned hit=levels ? (x>=0 && x<levels && allowed[(size_t)x]) : (x>=low && x<=high);
            result[first]=hit;total+=hit;
        }
        parts[k]=total;
    });
    size_t total=0;
    for(size_t i=0;i<lanes(n);i++) total+=totals[i];
    return total;
}

// 1 union, 2 intersection, 3 difference, 4 complement.
size_t glass_merge(uint8_t *result,const uint8_t *previous,size_t n,int mode) {
    size_t totals[10],*parts=totals;
    distribute(n,^(size_t first,size_t last,size_t k){
        size_t total=0;
        for(;first+16<=last;first+=16) {
            uint8x16_t a=vld1q_u8(previous+first),b=vld1q_u8(result+first);
            uint8x16_t v=mode==1?vorrq_u8(a,b):mode==2?vandq_u8(a,b):mode==3?vbicq_u8(a,b):veorq_u8(a,vdupq_n_u8(1));
            vst1q_u8(result+first,v);
            total+=vaddlvq_u8(v);
        }
        for(;first<last;first++) {
            uint8_t a=previous[first],b=result[first];
            result[first]=mode==1?(a|b):mode==2?(a&b):mode==3?(a&!b):!a;
            total+=result[first];
        }
        parts[k]=total;
    });
    size_t total=0;
    for(size_t i=0;i<lanes(n);i++) total+=totals[i];
    return total;
}
GlassBounds glass_masked_bounds(const float *xy,const uint8_t *mask,size_t n) {
    GlassBounds ranges[10],*parts=ranges;
    distribute(n,^(size_t lo,size_t hi,size_t k){
        GlassBounds bounds=empty_bounds();
        for(size_t i=lo;i<hi;i++) if(mask[i]) {
            float x=xy[i*2],y=xy[i*2+1];
            if(fabsf(x)<1e30f && fabsf(y)<1e30f) include(&bounds,(GlassBounds){x,y,x,y});
        }
        parts[k]=bounds;
    });
    GlassBounds out=empty_bounds();
    for(size_t i=0;i<lanes(n);i++) include(&out,ranges[i]);
    return out;
}

// Only for CPU picking and selection in a rotated view. Frames project
// directly inside Metal and never copy their positions back to the CPU.
void glass_project(const float *xy,const float *z,size_t n,const float *m,float *out) {
    distribute(n,^(size_t i,size_t hi,size_t k){
        for(;i+4<=hi;i+=4) {
            float32x4x2_t v=vld2q_f32(xy+i*2);
            float32x4_t x=vsubq_f32(v.val[0],vdupq_n_f32(m[0]));
            float32x4_t y=vsubq_f32(v.val[1],vdupq_n_f32(m[1]));
            float32x4_t w=vsubq_f32(vld1q_f32(z+i),vdupq_n_f32(m[2]));
            v.val[0]=vfmaq_n_f32(vfmaq_n_f32(vmulq_n_f32(x,m[3]),y,m[4]),w,m[5]);
            v.val[1]=vfmaq_n_f32(vfmaq_n_f32(vmulq_n_f32(x,m[6]),y,m[7]),w,m[8]);
            vst2q_f32(out+i*2,v);
        }
        for(;i<hi;i++) {
            float x=xy[2*i]-m[0],y=xy[2*i+1]-m[1],w=z[i]-m[2];
            out[2*i]=x*m[3]+y*m[4]+w*m[5];
            out[2*i+1]=x*m[6]+y*m[7]+w*m[8];
        }
    });
}

// Private, cache-line separated histograms avoid contended increments.
void glass_tally(const float *classes,const uint8_t *mask,size_t n,size_t labels,intptr_t *counts) {
    if (!labels || labels>8193 || !counts) return;
    size_t stride=labels+16;
    intptr_t *local=calloc(lanes(n)*stride,sizeof(*local));
    if (!local) {
        for (size_t i=0;i<n;i++) if (mask[i] && classes[i]>=0 && classes[i]<labels) counts[(size_t)classes[i]]++;
        return;
    }
    distribute(n,^(size_t lo,size_t hi,size_t k){
        intptr_t *row=local+stride*k;
        for (size_t i=lo;i<hi;i++) {
            float x=classes[i];
            if (x>=0 && x<labels) row[(size_t)x]+=mask[i];
        }
    });
    for (size_t i=0;i<lanes(n);i++) for (size_t j=0;j<labels;j++) counts[j]+=local[i*stride+j];
    free(local);
}
