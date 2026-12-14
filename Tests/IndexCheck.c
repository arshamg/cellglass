#include "../Native/Glass.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <fcntl.h>
int main(void) {
    char path[200];snprintf(path,sizeof(path),".work/test-columns-%d",getpid());
    size_t columns[]={1,2,7,8,9,32,33,1451,32383};
    srand(35);
    for(int k=0;k<9;k++) {
        size_t n=66789, m=columns[k];
        GlassColumns *c=glass_columns_new(path,n,m);assert(c);
        int64_t *p=calloc(n+1,8);
        int32_t *idx=malloc(4*33*n);
        float *v=malloc(4*33*n);
        for(size_t i=0;i<n;i++) {
            size_t next=(i<10 || i%29==0)?0:rand()%33;
            p[i+1]=p[i]+next;
            for(int64_t j=p[i];j<p[i+1];j++) {
                idx[j]=rand()%m;
                v[j]=(float)(rand()%10001)*.001f;
            }
        }
        size_t cuts[]={0,10,65546,65547,n};
        for(size_t i=1;i<5;i++) {
            size_t lo=cuts[i-1];
            assert(glass_columns_append(c,lo,cuts[i]-lo,p+lo,idx+p[lo],v+p[lo]));
        }
        assert(glass_columns_finish(c));glass_columns_close(c);
        assert(!glass_columns_open(path,n,m+1));
        c=glass_columns_open(path,n,m);assert(c);
        for(int j=0;j<8;j++) {
            int col=j==0?0:j==1?(int)m-1:rand()%m;
            float *out=calloc(n,4);assert(glass_columns_read(c,col,out));
            for(size_t r=0;r<n;r++) {
                float expected=0;
                for(int64_t z=p[r];z<p[r+1];z++) if(idx[z]==col) expected+=v[z];
                assert(out[r]==expected);
            }
            free(out);
        }
        glass_columns_close(c);
        int fd=open(path,O_RDWR);assert(fd>=0);
        off_t last=lseek(fd,-1,SEEK_END);char b=0;
        assert(read(fd,&b,1)==1);b^=1;assert(pwrite(fd,&b,1,last)==1);close(fd);
        assert(!glass_columns_open(path,n,m));
        unlink(path); free(idx);free(v);free(p);
        printf("passed %zu columns\n",m);
    }
}
