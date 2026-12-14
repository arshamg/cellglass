#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// All HDF5 calls are isolated on the application's serial data queue.
// A negative handle indicates failure. Paths are relative to the H5AD root.
int64_t glass_open(const char *file);
void glass_close(int64_t file);
typedef struct { char **items; size_t count; } GlassText;
GlassText glass_keys(int64_t file, const char *path);
GlassText glass_strings(int64_t file, const char *path, size_t first, size_t count);
void glass_free_text(GlassText text);
char *glass_attr(int64_t file, const char *path, const char *attribute);
typedef struct {
    int64_t rows, cols;
    int rank; // 0 missing, -1 group, 1 vector, 2 matrix
    bool text;
} GlassShape;
GlassShape glass_shape(int64_t file, const char *path);
enum { GLASS_F32 = 1, GLASS_I64 = 2, GLASS_I32 = 3 };
bool glass_read(int64_t file, const char *path, size_t row, size_t nrows,
                size_t col, size_t ncols, int format, void *out);

typedef struct GlassChunks GlassChunks;
// Optional parallel fast path for ordinary little-endian 1D gzip datasets.
GlassChunks *glass_chunks(int64_t file, const char *path);
void glass_chunks_free(GlassChunks *chunks);
bool glass_expand(const GlassChunks *chunks, size_t first, size_t count, int format, void *out);
bool glass_decompress(const char *codec, const void *src, size_t len, void *dst, size_t cap, size_t *written);
void glass_sums(const float *values,const float *classes,const uint8_t *mask,
                size_t n,int nclass,double *sums,int32_t *nonzero,int32_t *valid);
void glass_gather_column(const int64_t *pointers, size_t rows, int64_t offset, const int32_t *indices,
                         const float *data, int32_t column, float *dest);
void glass_gather_rows(const int64_t *pointers, size_t rows, int64_t offset, const int32_t *indices,
                       const float *data, const int32_t *lookup, size_t features, float **dest);
typedef struct { float x0,y0,x1,y1; } GlassBounds;
GlassBounds glass_bounds(const float *xy, size_t n);
int64_t glass_pick(const float *xy, size_t n, float x, float y, float radius, const float *values,
                   int focus, const uint8_t *mask);
size_t glass_rect(const float *xy, size_t n, GlassBounds box, const float *values,
                  int focus, uint8_t *mask);
size_t glass_polygon(const float *xy, size_t n, const float *path, size_t vertices, GlassBounds box,
                     const float *values, int focus, uint8_t *mask);
uint32_t glass_crc32c(const void *bytes, size_t length);
size_t glass_unpacked_size(const char *codec, const void *src, size_t len);
uint32_t glass_checksum(const void *p, size_t n);
bool glass_direct(int64_t file, const char *path, size_t rows, size_t column, size_t width, float *dest);
void glass_stats(float *values,const float *xy,const float *z,size_t n,size_t labels,
                 int64_t *counts,double *sumX,double *sumY,double *sumZ,int64_t *valid);
void glass_project(const float *xy,const float *z,size_t n,const float *matrix,float *out);
bool glass_scatter(const int32_t *indices,const float *src,float *dest,size_t n,size_t cells);

void *glass_map_xy(int64_t file,const char *path,size_t rows,size_t *bytes,size_t *offset);
void glass_range(const float *data, size_t n, float *low, float *high);
bool glass_unpack_column(const void *source, size_t count, size_t srcStride,
                         int kind, void *target, size_t dstStride, int format);

typedef struct GlassColumns GlassColumns;
// An optional, lossless, read-only column cache. Each block stores a band
// of neighboring rows and up to eight columns in original row order.
GlassColumns *glass_columns_new(const char *path, size_t rows, size_t cols);
GlassColumns *glass_columns_open(const char *path, size_t rows, size_t cols);
bool glass_columns_append(GlassColumns *w, size_t row, size_t count,
                          const int64_t *p, const int32_t *indices, const float *values);
bool glass_columns_finish(GlassColumns *w);
bool glass_columns_read(GlassColumns *w, size_t column, float *output);
void glass_columns_close(GlassColumns *w);

size_t glass_search(const uint8_t *strings,const uint32_t *offsets,size_t count,
                    const uint8_t *query,size_t size,intptr_t *hits,uint8_t *ranks);
size_t glass_filter(const float *values,size_t n,float low,float high,
                    const uint8_t *allowed,size_t levels,uint8_t *result);
size_t glass_merge(uint8_t *result,const uint8_t *previous,size_t n,int mode);
GlassBounds glass_masked_bounds(const float *xy,const uint8_t *mask,size_t n);
void glass_tally(const float *classes,const uint8_t *mask,size_t n,size_t labels,intptr_t *counts);
