#include "../Native/Glass.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <assert.h>

static void compare(int64_t file, const char *key, size_t start, size_t width) {
    GlassShape s=glass_shape(file,key);
    assert(s.rows>0 && (s.rank==1 || s.rank==2));
    size_t length=s.rows*width*sizeof(float);
    float *a=malloc(length), *b=malloc(length);
    assert(a && b);
    assert(glass_direct(file,key,s.rows,start,width,a));
    assert(glass_read(file,key,0,s.rows,start,width,GLASS_F32,b));
    assert(!memcmp(a,b,length));
    assert(!glass_direct(file,key,s.rows-1,start,width,a));
    assert(!glass_direct(file,key,s.rows,(s.rank==2 ? s.cols : 1),1,a));
    printf("%s columns %zu..%zu matched HDF5, %zu values\n",key,start,start+width-1,length/sizeof(float));
    free(a); free(b);
}

int main(int argc, char **argv) {
    assert(argc==2);
    int64_t f=glass_open(argv[1]);
    assert(f>=0);
    GlassShape s=glass_shape(f,"obsm/X_umap");
    printf("%lld x %lld\n",s.rows,s.cols);
    assert(s.rank==2 && s.cols>=2);
    compare(f,"obsm/X_umap",0,2);
    compare(f,"obsm/X_umap",1,1);
    compare(f,"obs/cell_type/codes",0,1);
    size_t dims=glass_shape(f,"obsm/X_pca").cols;
    assert(dims>=3);
    compare(f,"obsm/X_pca",0,2);
    compare(f,"obsm/X_pca",1,2);
    compare(f,"obsm/X_pca",dims-2,2);
    compare(f,"obsm/X_pca",dims-1,1);
    const char *paths[]={"X/indices","X/data","X/indptr"};
    for (int i=0;i<3;i++) {
        int type=i==0?GLASS_I32:i==1?GLASS_F32:GLASS_I64;
        if (i==2 && dims==3) type=GLASS_I32;
        size_t width=type==GLASS_I64?8:4;
        const char *p=paths[i];
        GlassChunks *m=glass_chunks(f,p);
        assert(m);
        size_t length=glass_shape(f,p).rows;
        size_t n=length>2000003?2000003:length/2;
        size_t starts[]={0,length-n,(length-n>17 ? 17 : 1)};
        void *a=malloc(n*width),*b=malloc(n*width);
        for(int j=0;j<3;j++) {
            size_t start=starts[j];
            assert(glass_expand(m,start,n,type,a));
            assert(glass_read(f,p,start,n,0,1,type,b));
            assert(memcmp(a,b,width*n)==0);
        }
        printf("%s matched HDF5, %zu values\n",p,3*n);
        glass_chunks_free(m); free(a); free(b);
    }
    glass_close(f);
}
