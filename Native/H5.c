#include <sys/param.h>
#include "Glass.h"
#include <hdf5.h>
#include <libdeflate.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <unistd.h>
#include <sys/stat.h>

int64_t glass_open(const char *file) {
    H5Eset_auto2(H5E_DEFAULT, NULL, NULL);
    H5PLset_loading_state(0);  // local files cannot trigger external plug-ins
    hid_t props = H5Pcreate(H5P_FILE_ACCESS);
    H5Pset_fapl_sec2(props);
    H5Pset_cache(props, 0, 1031, 4 * 1024 * 1024, 0.75);
    hid_t f = H5Fopen(file, H5F_ACC_RDONLY, props);
    H5Pclose(props);
    return f;
}
void glass_close(int64_t file) { if (file >= 0) H5Fclose(file); }

// Only hard links within this file. Neither external datasets nor virtual
// datasets are needed for an AnnData document.
static hid_t object(hid_t f, const char *path) {
    if (!path || strlen(path) > 4095) return -1;
    if (strcmp(path,"/")==0 || !*path) return H5Oopen(f, "/", H5P_DEFAULT);
    char p[4096]; strcpy(p,path);
    for (char *s = p; ; s++) {
        if (*s && *s!='/') continue;
        const bool done = *s==0;
        *s=0;
        H5L_info2_t info;
        if (*p && (H5Lget_info2(f, p, &info, H5P_DEFAULT) < 0 || info.type != H5L_TYPE_HARD)) return -1;
        if (done) break;
        *s='/';
    }
    hid_t obj = H5Oopen(f, path, H5P_DEFAULT);
    if (obj >= 0 && H5Iget_type(obj) == H5I_DATASET) {
        hid_t prop = H5Dget_create_plist(obj);
        bool ok = H5Pget_external_count(prop)==0 && H5Pget_layout(prop)!=H5D_VIRTUAL;
        H5Pclose(prop);
        if (!ok) { H5Oclose(obj); return -1; }
    }
    return obj;
}

static int collect(hid_t group, const char *name, const H5L_info2_t *info, void *opaque) {
    (void)group;
    GlassText *text = opaque;
    if (info->type != H5L_TYPE_HARD || strlen(name) > 1024) return 0;
    if (text->count >= 100000) return 1;
    if (text->count % 64 == 0) {
        char **tmp = realloc(text->items, (text->count+64) * sizeof(char *));
        if (!tmp) return -1;
        text->items = tmp;
    }
    char *item = strdup(name);
    if (!item) return -1;
    text->items[text->count++] = item;
    return 0;
}
GlassText glass_keys(int64_t file, const char *path) {
    GlassText out = {0};
    hid_t g = object(file,path);
    if (g >= 0) {
        H5Literate2(g,H5_INDEX_NAME,H5_ITER_INC,NULL,collect,&out);
        H5Oclose(g);
    }
    return out;
}
void glass_free_text(GlassText t) {
    for (size_t i=0;i<t.count;i++) free(t.items[i]);
    free(t.items);
}

char *glass_attr(int64_t file, const char *path, const char *attribute) {
    char *result = NULL;
    hid_t obj = object(file,path);
    if (obj < 0) return NULL;
    hid_t a = H5Aopen(obj, attribute, H5P_DEFAULT);
    if (a >= 0) {
        hid_t t = H5Aget_type(a), s = H5Aget_space(a);
        if (H5Tget_class(t)==H5T_STRING && H5Sget_simple_extent_npoints(s)==1) {
            if (H5Tis_variable_str(t)>0) {
                char *x = NULL;
                if (H5Aread(a,t,&x)>=0 && x) {
                    result = strdup(x);
                    H5free_memory(x);
                }
            } else if (H5Tget_size(t) < 65536) {
                result = calloc(H5Tget_size(t)+1,1);
                if (result && H5Aread(a,t,result)<0) { free(result); result = NULL; }
            }
        }
        H5Sclose(s); H5Tclose(t); H5Aclose(a);
    }
    H5Oclose(obj);
    return result;
}

GlassShape glass_shape(int64_t file, const char *path) {
    GlassShape shape = {0};
    hid_t obj = object(file,path);
    if (obj < 0) return shape;
    if (H5Iget_type(obj)==H5I_DATASET) {
        hid_t s = H5Dget_space(obj), t = H5Dget_type(obj);
        int rank = H5Sget_simple_extent_ndims(s);
        if (rank==1 || rank==2) {
            hsize_t dims[2]={0,1};
            H5Sget_simple_extent_dims(s,dims,NULL);
            shape = (GlassShape){(int64_t)dims[0],(int64_t)dims[1],rank,H5Tget_class(t)==H5T_STRING};
        }
        H5Tclose(t); H5Sclose(s);
    } else if (H5Iget_type(obj)==H5I_GROUP) {
        shape.rank = -1;
        hid_t a = H5Aopen(obj,"shape",H5P_DEFAULT);
        if (a >= 0) {
            hid_t s = H5Aget_space(a);
            int64_t dims[2]={0,0};
            if (H5Sget_simple_extent_npoints(s)==2 && H5Aread(a,H5T_NATIVE_INT64,dims)>=0) {
                shape.rows = dims[0]; shape.cols = dims[1];
            }
            H5Sclose(s); H5Aclose(a);
        }
    }
    H5Oclose(obj);
    return shape;
}

static bool select_span(hid_t space, hsize_t row, hsize_t rows, hsize_t col, hsize_t cols) {
    int rank = H5Sget_simple_extent_ndims(space);
    if (rank!=1 && rank!=2) return false;
    hsize_t dims[2]={0,1}, offset[2]={row,col}, size[2]={rows,cols};
    H5Sget_simple_extent_dims(space,dims,NULL);
    if (row>dims[0] || rows>dims[0]-row || col>dims[1] || cols>dims[1]-col) return false;
    if (row==0 && rows==dims[0] && col==0 && cols==dims[1]) return true;
    return H5Sselect_hyperslab(space,H5S_SELECT_SET,offset,NULL,size,NULL)>=0;
}

GlassText glass_strings(int64_t file, const char *path, size_t first, size_t count) {
    GlassText out = {0};
    if (count==0 || count>2000000) return out;
    hid_t ds = object(file,path);
    if (ds < 0) return out;
    hid_t type = H5Dget_type(ds), fs = H5Dget_space(ds);
    hsize_t dims[1]={count};
    hid_t ms = H5Screate_simple(1,dims,NULL);
    if (H5Tget_class(type)==H5T_STRING && select_span(fs,first,count,0,1)) {
        bool variable = H5Tis_variable_str(type)>0;
        size_t stride = variable ? sizeof(char *) : H5Tget_size(type);
        if (stride>0 && stride<=268435456/count) {
            void *temp = calloc(count,stride);
            if (temp && H5Dread(ds,type,ms,fs,H5P_DEFAULT,temp)>=0) {
                out.items = calloc(count,sizeof(char *));
                for (size_t i=0;out.items && i<count;i++) {
                    const char *x = variable ? ((char **)temp)[i] : (char *)temp+i*stride;
                    out.items[i] = strndup(x ? x : "",variable ? 65536 : stride);
                    if (!out.items[i]) break;
                    out.count++;
                }
                if (variable) H5Treclaim(type,ms,H5P_DEFAULT,temp);
            }
            free(temp);
        }
    }
    H5Sclose(ms); H5Sclose(fs); H5Tclose(type); H5Oclose(ds);
    return out;
}

bool glass_read(int64_t file, const char *path, size_t row, size_t nrows,
                size_t col, size_t ncols, int format, void *out) {
    if (!nrows || !ncols) return true;
    if (!out || nrows > SIZE_MAX/ncols) return false;
    hid_t ds = object(file,path);
    if (ds < 0) return false;
    hid_t fs = H5Dget_space(ds);
    hsize_t dims[1]={nrows*ncols};
    hid_t ms = H5Screate_simple(1,dims,NULL);
    hid_t type = format==GLASS_F32 ? H5T_NATIVE_FLOAT : (format==GLASS_I64 ? H5T_NATIVE_INT64 : H5T_NATIVE_INT32);
    bool ok = select_span(fs,row,nrows,col,ncols) && H5Dread(ds,type,ms,fs,H5P_DEFAULT,out)>=0;
    H5Sclose(ms); H5Sclose(fs); H5Oclose(ds);
    return ok;
}

// Map HDF5's chunk addresses once on the serial lane. Parallel workers use
// pread + independent inflaters, never a concurrent call into libhdf5.
struct Chunk { off_t address; uint32_t size; };
struct GlassChunks {
    int fd, width, numeric;
    size_t length, chunk, count, largest;
    off_t end;
    struct Chunk *entries;
};
static int record_chunk(const hsize_t *offset, unsigned mask, haddr_t address, hsize_t size, void *user) {
    GlassChunks *m = user;
    size_t i = offset[0]/m->chunk;
    if (mask || !size || size>64*1024*1024 || address>(uint64_t)m->end || size>(uint64_t)m->end-address ||
        i>=m->count || offset[0]%m->chunk || m->entries[i].size) return -1;
    m->entries[i]=(struct Chunk){(off_t)address,(uint32_t)size};
    if (size>m->largest) m->largest=size;
    return 0;
}
void glass_chunks_free(GlassChunks *m) { if (m) { free(m->entries); free(m); } }
GlassChunks *glass_chunks(int64_t file,const char *path) {
    hid_t ds = object(file,path);
    if (ds<0) return NULL;
    hid_t p=H5Dget_create_plist(ds), t=H5Dget_type(ds), s=H5Dget_space(ds);
    GlassChunks *m=NULL;
    hsize_t dims[1], chunk[1];
    void *handle=NULL;
    struct stat st;
    bool isfloat=H5Tequal(t,H5T_IEEE_F32LE)>0;
    if (H5Sget_simple_extent_ndims(s)!=1 || H5Sget_simple_extent_dims(s,dims,NULL)<0 || !dims[0] ||
        H5Pget_layout(p)!=H5D_CHUNKED || H5Pget_chunk(p,1,chunk)!=1 || chunk[0]>4*1024*1024 ||
        H5Pget_nfilters(p)!=1 || H5Pget_filter2(p,0,NULL,NULL,NULL,0,NULL,NULL)!=H5Z_FILTER_DEFLATE ||
        (!isfloat && H5Tequal(t,H5T_STD_I32LE)<=0 && H5Tequal(t,H5T_STD_I64LE)<=0) ||
        H5Fget_vfd_handle(file,H5P_DEFAULT,&handle)<0 || !handle || fstat(*(int *)handle,&st)) goto done;
    m=calloc(1,sizeof(*m));
    if (!m) goto done;
    m->fd=*(int *)handle; m->end=st.st_size; m->width=(int)H5Tget_size(t);
    m->numeric=isfloat ? GLASS_F32 : (m->width==4 ? GLASS_I32 : GLASS_I64);
    m->length=dims[0]; m->chunk=chunk[0]; m->count=1+(m->length-1)/m->chunk;
    if (m->count>4000000 || !(m->entries=calloc(m->count,sizeof(*m->entries))) ||
        H5Dchunk_iter(ds,H5P_DEFAULT,record_chunk,m)<0) {
        glass_chunks_free(m); m=NULL;
    }
done:
    H5Pclose(p); H5Tclose(t); H5Sclose(s); H5Oclose(ds);
    return m;
}
bool glass_expand(const GlassChunks *m, size_t first, size_t count, int format, void *out) {
    if (!m || !count || first>=m->length || count>m->length-first || !out ||
        (format!=m->numeric && !(format==GLASS_I32 && m->numeric==GLASS_I64))) return false;
    size_t begin=first/m->chunk, end=(first+count-1)/m->chunk+1;
    size_t workers = MIN(10, end-begin);
    __block atomic_bool ok=true;
    dispatch_apply(workers,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t w){
        struct libdeflate_decompressor *d=libdeflate_alloc_decompressor();
        size_t capacity=m->chunk*m->width;
        void *raw=malloc(capacity), *encoded=malloc(m->largest);
        if (!raw || !encoded || !d) atomic_store(&ok,false);
        for (size_t k=begin+w*(end-begin)/workers; k<begin+(w+1)*(end-begin)/workers && atomic_load(&ok); k++) {
            struct Chunk c=m->entries[k];
            size_t n=0;
            if (!c.size || pread(m->fd,encoded,c.size,c.address)!=c.size ||
                libdeflate_zlib_decompress(d,encoded,c.size,raw,capacity,&n)!=LIBDEFLATE_SUCCESS || n!=capacity) {
                atomic_store(&ok,false); break;
            }
            size_t lo=MAX(first,k*m->chunk), hi=MIN(first+count,(k+1)*m->chunk);
            if (format==m->numeric)
                memcpy((char *)out+(lo-first)*m->width,(char *)raw+(lo-k*m->chunk)*m->width,(hi-lo)*m->width);
            else {
                const int64_t *in=raw;
                int32_t *dst=out;
                for (size_t i=lo;i<hi;i++) {
                    int64_t value=in[i-k*m->chunk];
                    dst[i-first]=value>=0 && value<=INT32_MAX ? (int32_t)value : -1;
                }
            }
        }
        libdeflate_free_decompressor(d); free(raw); free(encoded);
    });
    return atomic_load(&ok);
}

// Specialize the hot paths for embeddings and category codes. A flat 1-D
// HDF5 destination for a column-chunked 2-D dataset triggers scalar selection
// work even for an all-rows request. Interleave separate x/y blocks in NEON.
#include <arm_neon.h>
typedef struct {
    struct Chunk *items;
    size_t outer, stripes, height, width, biggest, start;
    bool matrix;
    off_t size;
} Tiles;
static int record_tile(const hsize_t *offset,unsigned mask,haddr_t address,hsize_t size,void *ctx) {
    Tiles *t=ctx;
    size_t j=t->matrix?offset[1]/t->width:0;
    if (j<t->start || j-t->start>=t->stripes) return 0;
    j-=t->start;
    if (offset[0]%t->height || offset[0]/t->height>=t->outer || size>64*1024*1024 ||
        mask || address>(haddr_t)t->size || size>t->size-address) return -1;
    struct Chunk *entry=t->items+(offset[0]/t->height)*t->stripes+j;
    if (entry->size || !size) return -1;
    t->biggest=MAX(t->biggest,(size_t)size);
    *entry=(struct Chunk){address,(uint32_t)size};
    return 0;
}
static inline void widen(float *out, const void *p, int bytes, size_t n) {
    if (bytes==1) {
        const int8_t *v=p;
        for (size_t i=0;i<n;i++) out[i]=(float)v[i];
    } else if (bytes==2) {
        const int16_t *v=p;
        for (size_t i=0;i<n;i++) out[i]=(float)v[i];
    } else {
        const int32_t *v=p;
        for (size_t i=0;i<n;i++) out[i]=(float)v[i];
    }
}

bool glass_direct(int64_t file,const char *path,size_t rows,size_t column,size_t width,float *dest) {
    if (rows<32768 || rows>120000000 || !width || width>2) return false;
    hid_t ds=object(file,path);
    if (ds<0) return false;
    hid_t t=H5Dget_type(ds),p=H5Dget_create_plist(ds),s=H5Dget_space(ds);
    bool isf=H5Tequal(t,H5T_IEEE_F32LE)>0;
    int bytes=(int)H5Tget_size(t);
    bool result=false;
    hsize_t dims[2]={0,1},tile[2]={1,1};
    void *handle=NULL;
    struct stat st;
    Tiles plan={0};
    __block atomic_bool ok=true;
    int rank=H5Sget_simple_extent_ndims(s);
    if (rank<1 || rank>2 || H5Sget_simple_extent_dims(s,dims,NULL)<0 || dims[0]!=rows || column>=dims[1] || width>dims[1]-column || dims[1]>1024 ||
        (!isf && (width!=1 || dims[1]!=width || (H5Tequal(t,H5T_STD_I8LE)<=0 && H5Tequal(t,H5T_STD_I16LE)<=0 && H5Tequal(t,H5T_STD_I32LE)<=0))) ||
        H5Fget_vfd_handle(file,H5P_DEFAULT,&handle)<0 || !handle || fstat(*(int *)handle,&st)) goto finish;

    int fd=*(int *)handle;
    if (H5Pget_layout(p)==H5D_CONTIGUOUS) {
        if (width!=dims[1]) goto finish;
        haddr_t off=H5Dget_offset(ds);
        if (off>(haddr_t)st.st_size || bytes*rows*width>st.st_size-off) goto finish;
        size_t tasks=MIN((size_t)10,1+rows/65536);
        dispatch_apply(tasks,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t j){
            size_t lo=j*rows/tasks, n=(j+1)*rows/tasks-lo;
            size_t length=bytes*width*n;
            void *buffer=isf ? (void *)(dest+lo*width) : malloc(length);
            if (!buffer || pread(fd,buffer,length,off+bytes*lo*width)!=(ssize_t)length) atomic_store(&ok,false);
            else if (!isf) widen(dest+lo,buffer,bytes,n);
            if (!isf) free(buffer);
        });
    } else {
        if (H5Pget_layout(p)!=H5D_CHUNKED || H5Pget_chunk(p,2,tile)!=rank || !tile[0] || tile[0]>2000000 ||
            !tile[1] || tile[1]>1024 || tile[1]*tile[0]>2097152 || H5Pget_nfilters(p)!=1 ||
            H5Pget_filter2(p,0,NULL,NULL,NULL,0,NULL,NULL)!=H5Z_FILTER_DEFLATE) goto finish;
        plan.height=tile[0]; plan.width=tile[1]; plan.size=st.st_size;
        plan.matrix=rank==2;plan.start=column/plan.width;
        plan.stripes=(column+width-1)/plan.width-plan.start+1;
        plan.outer=1+(rows-1)/plan.height;
        if (plan.outer>1000000) goto finish;
        plan.items=calloc(plan.outer*plan.stripes,sizeof(struct Chunk));
        if (!plan.items || H5Dchunk_iter(ds,H5P_DEFAULT,record_tile,&plan)<0) goto finish;
        size_t workers=MIN((size_t)10,plan.outer);
        dispatch_apply(workers,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t w){
            struct libdeflate_decompressor *d=libdeflate_alloc_decompressor();
            size_t cap=plan.height*bytes*plan.width;
            char *raw=malloc(cap*plan.stripes),*compressed=malloc(plan.biggest);
            if (!d || !raw || !compressed) atomic_store(&ok,false);
            for (size_t i=w;i<plan.outer && atomic_load(&ok);i+=workers) {
                for (size_t j=0;j<plan.stripes;j++) {
                    struct Chunk c=plan.items[i*plan.stripes+j];
                    size_t n=0;
                    if (!c.size || pread(fd,compressed,c.size,c.address)!=c.size ||
                        libdeflate_zlib_decompress(d,compressed,c.size,raw+j*cap,cap,&n)!=LIBDEFLATE_SUCCESS || n!=cap) {
                        atomic_store(&ok,false);break;
                    }
                }
                if (!atomic_load(&ok)) break;
                size_t lo=i*plan.height,n=MIN(plan.height,rows-lo);
                if (!isf) widen(dest+lo,raw,bytes,n);
                else if (plan.stripes==1 && plan.width==width) memcpy(dest+width*lo,raw,n*width*bytes);
                else if (plan.width!=1) {
                    for(size_t c=0;c<width;c++) {
                        size_t stripe=(column+c)/plan.width-plan.start;
                        const float *in=(const float *)(raw+stripe*cap)+(column+c)%plan.width;
                        for(size_t k=0;k<n;k++) dest[(lo+k)*width+c]=in[k*plan.width];
                    }
                } else {
                    const float *x=(const float *)raw, *y=(const float *)(raw+cap);
                    size_t k=0;
                    for (;k+4<=n;k+=4) {
                        float32x4x2_t v={vld1q_f32(x+k),vld1q_f32(y+k)};
                        vst2q_f32(dest+2*(lo+k),v);
                    }
                    for (;k<n;k++) { dest[2*(lo+k)]=x[k];dest[2*(lo+k)+1]=y[k]; }
                }
            }
            libdeflate_free_decompressor(d); free(compressed);free(raw);
        });
    }
    result=atomic_load(&ok);
finish:
    free(plan.items);
    H5Sclose(s);H5Pclose(p);H5Tclose(t);H5Oclose(ds);
    return result;
}


#include <sys/mman.h>
// Map complete contiguous float2 datasets only. Retain the aligned region so
// Metal can bind a byte offset into the very same VM pages.
void *glass_map_xy(int64_t file,const char *path,size_t rows,size_t *bytes,size_t *offset) {
    if (rows<65536 || rows>120000000) return NULL;
    hid_t ds=object(file,path);
    if (ds<0) return NULL;
    hid_t t=H5Dget_type(ds),p=H5Dget_create_plist(ds),s=H5Dget_space(ds);
    void *result=NULL,*handle=NULL;
    hsize_t dims[2];
    struct stat st;
    if (H5Sget_simple_extent_ndims(s)==2 && H5Sget_simple_extent_dims(s,dims,NULL)==2 &&
        dims[0]==rows && dims[1]==2 && H5Tequal(t,H5T_IEEE_F32LE)>0 &&
        H5Pget_layout(p)==H5D_CONTIGUOUS && H5Fget_vfd_handle(file,H5P_DEFAULT,&handle)>=0 &&
        handle && !fstat(*(int *)handle,&st)) {
        haddr_t address=H5Dget_offset(ds);
        if (address%8==0 && address<=(haddr_t)st.st_size && rows*8<=st.st_size-address) {
            size_t page=getpagesize();
            *offset=address%page;
            *bytes=((*offset+8*rows+page-1)/page)*page;
            result=mmap(NULL,*bytes,PROT_READ|PROT_WRITE,MAP_PRIVATE,*(int *)handle,address-*offset);
            if (result==MAP_FAILED) result=NULL;
        }
    }
    H5Sclose(s);H5Pclose(p);H5Tclose(t);H5Oclose(ds);
    return result;
}
