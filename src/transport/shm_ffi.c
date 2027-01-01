/* FFI shim for the same-host shared-memory bulk transport.
 * Headers are avoided on purpose so this compiles with a minimal Clang
 * install; prototypes below are the Linux libc ABI (mmap, munmap, memcpy). */
#include <stdint.h>

typedef unsigned long usize;

extern void *mmap(void *addr, usize len, int32_t prot, int32_t flags, int32_t fd, int64_t offset);
extern int32_t munmap(void *addr, usize len);
extern void *memcpy(void *dst, const void *src, usize n);

#define FLESH_PROT_READ 1
#define FLESH_PROT_WRITE 2
#define FLESH_MAP_SHARED 1

uint64_t flesh_shm_map_rw(int32_t fd, uint64_t len) {
    void *p = mmap((void *)0, (usize)len, FLESH_PROT_READ | FLESH_PROT_WRITE, FLESH_MAP_SHARED, fd, 0);
    if (p == (void *)-1) {
        return 0;
    }
    return (uint64_t)(usize)p;
}

uint64_t flesh_shm_map_ro(int32_t fd, uint64_t len) {
    void *p = mmap((void *)0, (usize)len, FLESH_PROT_READ, FLESH_MAP_SHARED, fd, 0);
    if (p == (void *)-1) {
        return 0;
    }
    return (uint64_t)(usize)p;
}

int32_t flesh_shm_unmap(uint64_t addr, uint64_t len) {
    if (addr == 0) {
        return 0;
    }
    return munmap((void *)(usize)addr, (usize)len) == 0 ? 1 : 0;
}

void flesh_shm_write(uint64_t addr, uint64_t off, const uint8_t *src, uint64_t len) {
    memcpy((void *)(usize)(addr + off), src, (usize)len);
}

void flesh_shm_read(uint64_t addr, uint64_t off, uint8_t *dst, uint64_t len) {
    memcpy(dst, (const void *)(usize)(addr + off), (usize)len);
}

uint64_t flesh_shm_load_u64(uint64_t addr, uint64_t off) {
    return __atomic_load_n((uint64_t *)(usize)(addr + off), __ATOMIC_ACQUIRE);
}

void flesh_shm_store_u64(uint64_t addr, uint64_t off, uint64_t v) {
    __atomic_store_n((uint64_t *)(usize)(addr + off), v, __ATOMIC_RELEASE);
}

extern int32_t setsockopt(int32_t fd, int32_t level, int32_t optname, const void *optval, uint32_t optlen);

int32_t flesh_shm_sockopt_reuse(int32_t fd) {
    int32_t one = 1;
    int32_t a = setsockopt(fd, 1 /* SOL_SOCKET */, 2 /* SO_REUSEADDR */, &one, 4);
    int32_t b = setsockopt(fd, 1 /* SOL_SOCKET */, 15 /* SO_REUSEPORT */, &one, 4);
    return (a == 0 && b == 0) ? 1 : 0;
}
