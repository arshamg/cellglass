#include "Glass.h"
#include <dispatch/dispatch.h>
#include <compression.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <sys/param.h>

#define MAGIC UINT64_C(0x43474C4153533031)
#define BATCH 4194304
#define WIDTH 8
#define HEADER (4*WIDTH)
#define MAX_TABLE (192*1024*1024)
#define PACKED (1u<<31)
#define WORKERS 8

typedef struct {
    uint64_t signature,rows,columns,bands,end;
    uint32_t checksum,pad;
} FileInfo;

typedef struct {
    uint64_t offset;
    uint32_t size,decoded,crc,base;
} Block;

struct GlassColumns {
    FileInfo info;
    int fd;
    size_t groups,nextRow,capacity;
    Block *blocks;
};

static GlassColumns *make_columns(int fd,size_t rows,size_t columns) {
    if (fd<0) return NULL;
    GlassColumns *s=calloc(1,sizeof(*s));
    if(!s) { close(fd);return NULL; }
    s->fd=fd;
    s->groups=(columns+WIDTH-1)/WIDTH;
    s->info=(FileInfo){MAGIC,rows,columns,0,sizeof(FileInfo),0,0};
    return s;
}
void glass_columns_close(GlassColumns *s) {
    if(!s) return;
    close(s->fd);free(s->blocks);free(s);
}
GlassColumns *glass_columns_new(const char *path,size_t rows,size_t columns) {
    return make_columns(open(path,O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600),rows,columns);
}
static bool write_bytes(int fd,const void *src,size_t count,size_t offset) {
    const uint8_t *p=src;
    while(count) {
        ssize_t n=pwrite(fd,p,count,(off_t)offset);
        if(n<=0) return false;
        count-=n; p+=n; offset+=n;
    }
    return true;
}
static size_t blockStart(size_t group,const uint32_t *starts) {
    return HEADER*group+6ull*starts[group*WIDTH];
}

// Histogram, prefix scan and stable scatter. Workers own disjoint positions
// within each column. Each entry retains its exact bit pattern and row number.
static bool transpose(size_t columns,size_t rows,const int64_t *p,const int32_t *idx,
                      const float *data,uint32_t *starts,uint8_t *dst) {
    size_t stride=(columns+15)&~15ull;
    uint32_t *hist=calloc(stride*WORKERS,sizeof(*hist));
    if(!hist) return false;
    __block atomic_bool ok=true;
    dispatch_queue_t q=dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0);
    dispatch_apply(WORKERS,q,^(size_t lane){
        uint32_t *h=hist+lane*stride;
        size_t lo=p[rows*lane/WORKERS]-p[0],hi=p[rows*(lane+1)/WORKERS]-p[0];
        for(size_t t=lo;t<hi;t++) {
            if((size_t)idx[t]>=columns) { atomic_store(&ok,false);return; }
            h[idx[t]]++;
        }
    });
    if(!atomic_load(&ok)) {free(hist);return false;}
    uint32_t n=0;
    for(size_t c=0;c<columns;c++) {
        starts[c]=n;
        for(size_t lane=0;lane<WORKERS;lane++) {
            uint32_t *h=hist+lane*stride;
            uint32_t count=h[c];h[c]=n;n+=count;
        }
    }
    starts[columns]=n;
    dispatch_apply(WORKERS,q,^(size_t lane){
        uint32_t *h=hist+lane*stride;
        size_t first=rows*lane/WORKERS,last=rows*(lane+1)/WORKERS;
        for(size_t r=first;r<last;r++) {
            uint16_t rel=(uint16_t)r;
            for(int64_t j=p[r]-p[0];j<p[r+1]-p[0];j++) {
                uint32_t c=idx[j],g=c/WIDTH;
                uint32_t base=starts[g*WIDTH];
                uint32_t at=h[c]++-base;
                uint32_t length=starts[MIN((g+1)*WIDTH,columns)]-base;
                uint8_t *v=dst+HEADER*(g+1)+6ull*base;
                memcpy(v+4*at,data+j,4);
                memcpy(v+length*4+2*at,&rel,2);
            }
        }
    });
    free(hist);
    return true;
}

bool glass_columns_append(GlassColumns *s,size_t row,size_t count,const int64_t *p,
                          const int32_t *indices,const float *values) {
    if(!s || row!=s->nextRow || !count || count>65536 || !p || !indices || !values ||
       row+count>s->info.rows || p[count]-p[0]>BATCH) return false;
    const size_t columns=s->info.columns,groups=s->groups;
    const size_t len=groups*HEADER+6ull*(p[count]-p[0]);
    size_t entries=(s->info.bands+1)*groups;
    if(entries>MAX_TABLE/sizeof(Block)) return false;
    if(entries>s->capacity) {
        size_t target=MIN(entries*2,MAX_TABLE/sizeof(Block));
        Block *b=realloc(s->blocks,target*sizeof(Block));
        if(!b) return false;
        s->blocks=b;s->capacity=target;
    }
    Block *blocks=s->blocks+entries-groups;
    uint32_t *starts=malloc((columns+1)*sizeof(uint32_t));
    uint8_t *raw=malloc(len),*encoded=malloc(len);
    bool success=false;
    if(!starts || !raw || !encoded || !transpose(columns,count,p,indices,values,starts,raw)) goto done;
    dispatch_apply(MIN(WORKERS,groups),dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t lane){
        void *scratch=malloc(compression_encode_scratch_buffer_size(COMPRESSION_LZFSE));
        for(size_t g=lane;g<groups;g+=WORKERS) {
            size_t off=blockStart(g,starts);
            size_t size=(g+1==groups ? len:blockStart(g+1,starts))-off;
            for(size_t j=0;j<WIDTH;j++) {
                uint32_t end=starts[MIN(g*WIDTH+j+1,columns)]-starts[g*WIDTH];
                memcpy(raw+off+j*4,&end,4);
            }
            size_t compressed=0;
            if(size>=512) {
                compressed=compression_encode_buffer(encoded+off,size-1,raw+off,size,scratch,COMPRESSION_LZFSE);
            }
            if(!compressed) memcpy(encoded+off,raw+off,size);
            uint32_t bytes=compressed?(uint32_t)compressed:(uint32_t)size;
            blocks[g]=(Block){off,bytes|(compressed?PACKED:0),(uint32_t)size,
                              glass_crc32c(encoded+off,bytes),(uint32_t)row};
        }
        free(scratch);
    });
    size_t packed=0;
    for(size_t j=0;j<groups;j++) {
        Block *b=blocks+j;
        uint32_t num=b->size&~PACKED;
        memcpy(raw+packed,encoded+b->offset,num);
        b->offset=s->info.end+packed;
        packed+=num;
    }
    success=write_bytes(s->fd,raw,packed,s->info.end);
    if(success) {s->info.bands++;s->info.end+=packed;s->nextRow+=count;}
done:
    free(raw);free(encoded);free(starts);
    return success;
}
bool glass_columns_finish(GlassColumns *s) {
    if(!s || s->nextRow!=s->info.rows) return false;
    size_t bytes=s->groups*s->info.bands*sizeof(Block);
    s->info.checksum=glass_crc32c(s->blocks,bytes);
    return write_bytes(s->fd,s->blocks,bytes,s->info.end) &&
           write_bytes(s->fd,&s->info,sizeof(FileInfo),0) && fsync(s->fd)==0;
}

GlassColumns *glass_columns_open(const char *path,size_t rows,size_t columns) {
    if(!rows || !columns) return NULL;
    GlassColumns *s=make_columns(open(path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW),rows,columns);
    if(!s) return NULL;
    struct stat st;
    FileInfo *h=&s->info;
    if(fstat(s->fd,&st) || !S_ISREG(st.st_mode) || pread(s->fd,h,sizeof(*h),0)!=sizeof(*h) ||
       h->signature!=MAGIC || h->rows!=rows || h->columns!=columns || !h->bands ||
       h->bands>MAX_TABLE/sizeof(Block)/s->groups || h->end>(uint64_t)st.st_size) goto fail;
    size_t bytes=s->groups*h->bands*sizeof(Block);
    if(h->end+bytes!=(uint64_t)st.st_size || !(s->blocks=malloc(bytes)) ||
       pread(s->fd,s->blocks,bytes,h->end)!=(ssize_t)bytes || glass_crc32c(s->blocks,bytes)!=h->checksum) goto fail;
    uint32_t base=0;
    for(size_t i=0;i<h->bands*s->groups;i++) {
        const Block b=s->blocks[i];
        if(i%s->groups==0) {
            if((i && b.base<=base) || (!i && b.base) || b.base>=rows || b.base-base>65536) goto fail;
            base=b.base;
        }
        if(b.base!=base || b.offset<sizeof(FileInfo) || b.offset>h->end || (b.size&~PACKED)>h->end-b.offset ||
           b.decoded<HEADER || b.decoded>6*BATCH+HEADER || (b.decoded-HEADER)%6 ||
           (!(b.size&PACKED) && b.size!=b.decoded) || (b.size&~PACKED)>b.decoded) goto fail;
    }
    if(rows-base>65536) goto fail;
    return s;
fail:
    glass_columns_close(s);return NULL;
}

bool glass_columns_read(GlassColumns *s,size_t column,float *output) {
    if(!s || !s->blocks || !output || column>=s->info.columns) return false;
    const size_t group=column/WIDTH,pos=column%WIDTH;
    const size_t bands=s->info.bands,workers=MIN(WORKERS,bands);
    __block atomic_bool ok=true;
    dispatch_apply(workers,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t lane) {
        size_t first=bands*lane/workers,limit=bands*(lane+1)/workers;
        size_t cap=0;
        for(size_t i=first;i<limit;i++) cap=MAX(cap,s->blocks[i*s->groups+group].decoded);
        uint8_t *buf=malloc(2*cap);
        if(!buf) { atomic_store(&ok,false);return; }
        void *scratch=malloc(compression_decode_scratch_buffer_size(COMPRESSION_LZFSE));
        for(size_t i=first;i<limit;i++) {
            const Block b=s->blocks[i*s->groups+group];
            const size_t end=i+1==bands?s->info.rows:s->blocks[(i+1)*s->groups].base;
            size_t bytes=b.size&~PACKED;
            if(pread(s->fd,buf,bytes,b.offset)!=(ssize_t)bytes || glass_crc32c(buf,bytes)!=b.crc) {
                atomic_store(&ok,false);break;
            }
            const uint8_t *raw=buf;
            if(b.size&PACKED) {
                if(compression_decode_buffer(buf+cap,b.decoded,buf,bytes,scratch,COMPRESSION_LZFSE)!=b.decoded) {
                    atomic_store(&ok,false);break;
                }
                raw=buf+cap;
            }
            uint32_t a=0,z,n=(b.decoded-HEADER)/6;
            if(pos) memcpy(&a,raw+(pos-1)*4,4);
            memcpy(&z,raw+pos*4,4);
            if(z<a || z>n) {atomic_store(&ok,false);break;}
            const uint8_t *values=raw+HEADER,*rows=values+n*4;
            for(uint32_t j=a;j<z;j++) {
                uint16_t r; float v;
                memcpy(&r,rows+j*2,2); memcpy(&v,values+j*4,4);
                if(b.base+r>=end) {atomic_store(&ok,false);break;}
                output[b.base+r]+=v;
            }
        }
        free(scratch);free(buf);
    });
    return atomic_load(&ok);
}
