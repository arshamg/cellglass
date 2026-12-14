#include "../Native/Glass.h"
#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <dispatch/dispatch.h>

static double now(void) { return 1.e-6*clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static uint32_t seed=412;
static float unit(void) {
    seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;
    return (seed>>8)*0x1p-24f;
}
// Original all-edge test, with the same NEON box and ten work queues.
static size_t original(const float *xy,size_t n,const float *path,size_t vertices,GlassBounds b,uint8_t *mask) {
    glass_rect(xy,n,b,NULL,-1,mask);
    size_t result[10],*counts=result;
    dispatch_apply(10,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^(size_t lane){
        size_t hits=0;
        for (size_t i=lane*n/10;i<(lane+1)*n/10;i++) {
            if (!mask[i]) continue;
            float x=xy[i*2],y=xy[i*2+1];
            bool inside=false;
            for (size_t j=0,k=vertices-1;j<vertices;k=j++) {
                float xj=path[2*j],yj=path[2*j+1],xk=path[2*k],yk=path[2*k+1];
                if ((yj>y)!=(yk>y) && x<(xk-xj)*(y-yj)/(yk-yj)+xj) inside=!inside;
            }
            mask[i]=inside;
            hits+=inside;
        }
        counts[lane]=hits;
    });
    size_t total=0;
    for (int i=0;i<10;i++) total+=result[i];
    return total;
}
static void test_case(size_t n,int sides,int focus,bool cross,bool timed) {
    float *points=malloc(n*8),*values=malloc(n*4),*edges=malloc((size_t)8*sides);
    uint8_t *mask=malloc(n);
    assert(points && values && mask && edges);
    GlassBounds b={INFINITY,INFINITY,-INFINITY,-INFINITY};
    for (int j=0;j<sides;j++) {
        float angle=(float)(2*M_PI*j/sides);
        float x=cross?unit():.5f+.49f*cosf(angle);
        float y=cross?unit():.5f+.48f*sinf(angle);
        if (cross && j && j%8==0) y=edges[2*j-1];
        edges[2*j]=x;edges[2*j+1]=y;
        b.x0=fminf(x,b.x0);b.x1=fmaxf(x,b.x1);
        b.y0=fminf(y,b.y0);b.y1=fmaxf(y,b.y1);
    }
    for (size_t i=0;i<n;i++) {
        points[2*i]=unit();points[2*i+1]=unit();values[i]=i%5;
        if (i%801==0) points[2*i+1]=NAN;
    }
    memcpy(points,edges,sides*8);
    double t=now();
    size_t count=glass_polygon(points,n,edges,sides,b,values,focus,mask);
    double lasso=now()-t;
    if (timed) {
        // Compare every output bit across the two implementations.
        uint8_t *other=malloc(n);assert(other);
        const double start=now();
        size_t second=original(points,n,edges,sides,b,other);
        double baseline=now()-start;
        assert(second==count && memcmp(mask,other,n)==0);free(other);
        printf("mask CRC32 %u original %.4f ms\n",glass_checksum(mask,n),baseline);
    }
    if (!timed) {
        size_t hits=0;
        for (size_t i=0;i<n;i++) {
            float x=points[2*i],y=points[2*i+1];
            bool inside=false;
            if (focus<0 || values[i]==focus) {
                for (int j=0,k=sides-1;j<sides;k=j++) {
                    float a=edges[2*j],b=edges[2*j+1],c=edges[2*k],d=edges[2*k+1];
                    if ((b>y)!=(d>y) && x<(c-a)*(y-b)/(d-b)+a) inside=!inside;
                }
            }
            assert(inside==mask[i]);
            hits+=inside;
        }
        assert(count==hits);
    }
    for (int j=0;j<(timed?1:10);j++) {
        float x=unit(),y=unit(),r=(j==3)?0:.24f;
        const uint8_t *sel=j&1?mask:NULL;
        t=now();
        int64_t p=glass_pick(points,n,x,y,r,values,focus,sel);
        double elapsed=now()-t;
        if (timed) {
            printf("points %zu sides %d hits %zu lasso %.3f ms pick %.3f ms\n",n,sides,count,lasso,elapsed);
        } else {
            int64_t best=-1;float closest=r*r;
            for (size_t i=0;i<n;i++) {
                float dx=points[2*i]-x,dy=points[2*i+1]-y,d=dx*dx+dy*dy;
                if (d<closest && (focus<0 || values[i]==focus) && (!sel || sel[i])) {closest=d;best=i;}
            }
            assert(p==best);
        }
    }
    free(edges);free(points);free(values);free(mask);
}
int main(int argc,char **argv) {
    if (argc>1 && !strcmp(argv[1],"time")) {
        for(int i=0;i<7;i++) test_case(10000000,256,-1,false,true);
        return 0;
    }
    int cases[]={3,4,16,31,76,103,227,512,1031};
    for (int j=0;j<9;j++) test_case(70013,cases[j],j%3==0?3:-1,j%2==0,false);
    float xy[20]={0,1,1,0,1,1,1,0,3,3,4,4,5,5,6,6,7,7,8,8};
    assert(glass_pick(xy,10,0,0,4,NULL,-1,NULL)==0);
    puts("PASS nearest-point and even-odd lasso against scalar reference");
}
