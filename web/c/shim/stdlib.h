#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
void* malloc(size_t n);
void* calloc(size_t n, size_t sz);
void* realloc(void* p, size_t n);
void free(void* p);
void abort(void) __attribute__((noreturn));
void exit(int code);
int abs(int x);
long labs(long x);
int atoi(const char* s);
long strtol(const char* s, char** end, int base);
unsigned long strtoul(const char* s, char** end, int base);
void* aligned_alloc(size_t alignment, size_t size);
#ifdef B2_WASM_WRAPPED_ALLOC
void* b2w_malloc(size_t n);
void* b2w_calloc(size_t n, size_t sz);
void* b2w_realloc(void* p, size_t n);
void b2w_free(void* p);
void* b2w_aligned_alloc(size_t alignment, size_t size);
#define malloc b2w_malloc
#define calloc b2w_calloc
#define realloc b2w_realloc
#define free b2w_free
#define aligned_alloc b2w_aligned_alloc
#endif
void qsort(void* base, size_t n, size_t sz, int (*cmp)(const void*, const void*));
void* bsearch(const void* key, const void* base, size_t n, size_t sz, int (*cmp)(const void*, const void*));
#ifdef __cplusplus
}
#endif
