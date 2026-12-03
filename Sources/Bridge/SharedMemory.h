#include <fcntl.h>
#include <sys/mman.h>

// Swift cannot import the variadic shm_open on macOS.
static inline int createSharedImageMemory(const char *name) {
    return shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
}
