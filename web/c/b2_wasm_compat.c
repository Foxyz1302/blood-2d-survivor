// Freestanding wasm32 compatibility layer for Box2D 3.2.0.
// Replaces src/timer.c (POSIX/Win32/Apple threads and clocks) and supplies the
// few stdio symbols Box2D's logging paths reference.
#include <stdint.h>
#include <stddef.h>
#include <stdarg.h>
#include <stdlib.h>
#undef malloc
#undef calloc
#undef realloc
#undef free
#undef aligned_alloc

/* 64-byte aligned allocator wrappers (Box2D's b2Alloc needs 64-byte alignment). */
void* b2w_malloc(size_t n) { return b2w_aligned_alloc(64, n); }
void* b2w_calloc(size_t n, size_t sz) {
    size_t total = n * sz;
    void* p = b2w_aligned_alloc(64, total);
    if (p) { unsigned char* b = (unsigned char*)p; for (size_t i = 0; i < total; i++) b[i] = 0; }
    return p;
}
void b2w_free(void* p) {
    if (!p) return;
    void* raw = *(void**)((unsigned char*)p - 16);
    free(raw);
}
void* b2w_realloc(void* p, size_t n) {
    void* q = b2w_malloc(n);
    if (!q) return NULL;
    if (p) {
        size_t old = *(size_t*)((unsigned char*)p - 8);
        size_t m = old < n ? old : n;
        unsigned char* a = (unsigned char*)p;
        unsigned char* b = (unsigned char*)q;
        for (size_t i = 0; i < m; i++) b[i] = a[i];
        b2w_free(p);
    }
    return q;
}
void* b2w_aligned_alloc(size_t alignment, size_t size) {
    if (alignment < 64) alignment = 64;
    if (alignment & (alignment - 1)) return NULL;
    if (size > 0x7ffffff0u) return NULL;
    size_t total = size + alignment + 16;
    void* raw = malloc(total);
    if (!raw) return NULL;
    uintptr_t base = (uintptr_t)raw + 16;
    uintptr_t aligned = (base + alignment - 1) & ~(uintptr_t)(alignment - 1);
    unsigned char* hdr = (unsigned char*)aligned - 16;
    *(void**)hdr = raw;
    *(size_t*)(hdr + 8) = size;
    return (void*)aligned;
}

typedef struct _FILE FILE;
struct _FILE { int dummy; };
static FILE b2_wasm_file[3];
FILE* stdin = &b2_wasm_file[0];
FILE* stdout = &b2_wasm_file[1];
FILE* stderr = &b2_wasm_file[2];

int fprintf(FILE* f, const char* fmt, ...) { (void)f; (void)fmt; return 0; }
int vsnprintf(char* buf, size_t n, const char* fmt, va_list ap) {
    (void)fmt; (void)ap;
    if (buf != NULL && n > 0) { buf[0] = 0; }
    return 0;
}
int sprintf(char* buf, const char* fmt, ...) { (void)fmt; if (buf) buf[0] = 0; return 0; }
int puts(const char* s) { (void)s; return 0; }
FILE* fopen(const char* path, const char* mode) { (void)path; (void)mode; return NULL; }
int fclose(FILE* f) { (void)f; return 0; }
size_t fwrite(const void* p, size_t sz, size_t n, FILE* f) { (void)p; (void)sz; (void)f; return 0; }
size_t fread(void* p, size_t sz, size_t n, FILE* f) { (void)p; (void)sz; (void)f; return 0; }
int fseek(FILE* f, long off, int whence) { (void)f; (void)off; (void)whence; return -1; }
long ftell(FILE* f) { (void)f; return -1; }
int fputs(const char* s, FILE* f) { (void)s; (void)f; return 0; }
void exit(int code) { (void)code; __builtin_trap(); }
void abort(void) { __builtin_trap(); }
int abs(int x) { return x < 0 ? -x : x; }
long labs(long x) { return x < 0 ? -x : x; }
int atoi(const char* s) { (void)s; return 0; }
int fputc(int c, FILE* f) { (void)f; return c; }
void qsort(void* base, size_t n, size_t sz, int (*cmp)(const void*, const void*)) { (void)base; (void)n; (void)sz; (void)cmp; }
char* strncpy(char* dst, const char* src, size_t n) { size_t i = 0; if (n) { for (; i + 1 < n && src[i]; i++) dst[i] = src[i]; dst[i] = 0; } return dst; }

uint64_t b2GetTicks(void) { return 0; }
float b2GetMilliseconds(uint64_t ticks) { (void)ticks; return 0.0f; }
float b2GetMillisecondsAndReset(uint64_t* ticks) { if (ticks) *ticks = 0; return 0.0f; }
void b2Yield(void) {}

typedef struct b2Mutex { int locked; } b2Mutex;
typedef struct b2Semaphore { int count; } b2Semaphore;
typedef struct b2Thread { int dummy; } b2Thread;
typedef void b2ThreadFunction(void* context);

b2Mutex* b2CreateMutex(void) {
    b2Mutex* m = (b2Mutex*)malloc(sizeof(b2Mutex));
    if (m) m->locked = 0;
    return m;
}
void b2DestroyMutex(b2Mutex* m) { free(m); }
void b2LockMutex(b2Mutex* m) { if (m) m->locked = 1; }
void b2UnlockMutex(b2Mutex* m) { if (m) m->locked = 0; }

b2Semaphore* b2CreateSemaphore(int initCount) {
    b2Semaphore* s = (b2Semaphore*)malloc(sizeof(b2Semaphore));
    if (s) s->count = initCount;
    return s;
}
void b2DestroySemaphore(b2Semaphore* s) { free(s); }
void b2WaitSemaphore(b2Semaphore* s) { (void)s; }
void b2SignalSemaphore(b2Semaphore* s) { if (s) s->count += 1; }

b2Thread* b2CreateThread(b2ThreadFunction* function, void* context, const char* name) {
    (void)function; (void)context; (void)name;
    return NULL;
}
void b2JoinThread(b2Thread* t) { free(t); }
