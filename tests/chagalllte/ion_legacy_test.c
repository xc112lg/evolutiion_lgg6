// Host regression harness; includes the actual libion source via -DSOURCE.
#include <assert.h>
#include <errno.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <linux/ion.h>
#include <linux/ion_4.19.h>
#include <ion/ion.h>

static int logs, closes, fail_mapping, modern_probe;
static void test_log(const char *format, ...) {
    (void)format;
    ++logs;
    errno = EIO; // Logging must not replace the operation's errno.
}
static int test_ioctl(int fd, unsigned long req, ...) {
    req = (unsigned int)req; // The kernel's ioctl command is 32 bits.
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    if (fd < 0) { errno = EBADF; return -1; }
    if (req == ION_IOC_FREE) {
        errno = modern_probe ? ENOTTY : EINVAL;
        return -1;
    }
    if (req == ION_IOC_MAP) {
        ((struct ion_fd_data *)arg)->fd = 77;
        return 0;
    }
    errno = ENOTTY;
    return -1;
}
static void *test_mmap(void *addr, size_t length, int prot, int flags, int fd, off_t offset) {
    (void)addr; (void)length; (void)prot; (void)flags; (void)fd; (void)offset;
    if (fail_mapping) { errno = ENOMEM; return MAP_FAILED; }
    return (void *)0x10000;
}
static int test_close(int fd) {
    if (fd == 77) ++closes;
    errno = EIO;
    return 0;
}
#define ioctl test_ioctl
#define mmap test_mmap
#define close test_close
#include SOURCE
#undef close
#undef mmap
#undef ioctl

#define CHECK(value) do { if (!(value)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #value); return 1; } } while (0)
int main(int argc, char **argv) {
    CHECK(argc == 2);
    if (!strcmp(argv[1], "probe_log")) {
        CHECK(ion_is_legacy(3) == 1);
        CHECK(logs == 0);
    } else if (!strcmp(argv[1], "probe_retry")) {
        CHECK(ion_is_legacy(-1) == 1);
        modern_probe = 1;
        CHECK(ion_is_legacy(3) == 0);
    } else if (!strcmp(argv[1], "ioctl_errno")) {
        CHECK(ion_free(3, 123) == -EINVAL);
        CHECK(logs == 1);
    } else if (!strcmp(argv[1], "map_failure")) {
        int map_fd = -1;
        unsigned char *ptr = NULL;
        fail_mapping = 1;
        int result = ion_map(3, 123, 4096, PROT_READ, MAP_SHARED, 0, &ptr, &map_fd);
        CHECK(closes == 1);
        CHECK(result == -ENOMEM);
        CHECK(ptr == NULL && map_fd == -1);
    } else if (!strcmp(argv[1], "map_success")) {
        int map_fd = -1;
        unsigned char *ptr = NULL;
        CHECK(ion_map(3, 123, 4096, PROT_READ, MAP_SHARED, 0, &ptr, &map_fd) == 0);
        CHECK(ptr == (void *)0x10000 && map_fd == 77 && closes == 0);
    } else if (!strcmp(argv[1], "invalid_output")) {
        CHECK(ion_map(3, 123, 4096, PROT_READ, MAP_SHARED, 0, NULL, NULL) == -EINVAL);
    } else return 2;
    return 0;
}
