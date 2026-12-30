// Host adapters around the actual C2AllocationIon::Impl implementation.
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <iostream>
#include <limits>
#include <list>
#include <memory>
#include <mutex>
#include <sys/mman.h>
#include <thread>
#include <unistd.h>
#include <vector>
#define ALOGV(...) ((void)0)
#define ALOGD(...) ((void)0)
using c2_status_t = int;
using ion_user_handle_t = int;
constexpr int C2_OK=0, C2_BAD_VALUE=1, C2_NOT_FOUND=2;
template<int... E> int c2_map_errno(int err) { return err == 0 ? C2_OK : C2_BAD_VALUE; }
struct C2Fence {};
struct C2MemoryUsage { uint64_t expected; static constexpr uint64_t CPU_READ=1, CPU_WRITE=2; };
struct C2Allocator { using id_t = unsigned; };
struct C2Handle {};
struct C2HandleIon : C2Handle {
    int fd; size_t capacity;
    C2HandleIon(int f,size_t c):fd(f),capacity(c){}
    int bufferFd() const { return fd; }
    size_t size() const { return capacity; }
};
static std::atomic<int> frees{0}, ioctls{0};
int native_handle_close(C2HandleIon *h) { return close(h->fd); }
int ion_free(int, ion_user_handle_t) { ++frees; return 0; }
int ion_map(int, ion_user_handle_t, size_t size, int prot, int flags, off_t offset,
            unsigned char **base,int *fd) {
    ++ioctls;
    // This fake device exports fd 200 for the old ION_IOC_MAP path.
    *fd=dup(200);
    *base=static_cast<unsigned char *>(mmap(nullptr,size,prot,flags,*fd,offset));
    return *base == MAP_FAILED ? -errno : 0;
}
template<class T> class Mutexed {
    T value; std::mutex mutex;
public:
    class Locked {
        std::unique_lock<std::mutex> lock; T *ptr;
    public:
        Locked(Mutexed &m):lock(m.mutex),ptr(&m.value){}
        T *operator->(){return ptr;} T &operator*(){return *ptr;}
    };
    Locked lock(){ return Locked(*this); }
};
class C2AllocationIon {
public:
    class Impl;
};
// The test runner appends the source class, followed by the test body below.
