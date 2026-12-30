class Allocation : public C2AllocationIon::Impl {
public:
    Allocation(int fd, size_t size, ion_user_handle_t handle, int err=0)
        : Impl(-1,size,fd,handle,16,err) {}
};
#define CHECK(value) do { if (!(value)) { std::cerr << "FAIL line " << __LINE__ << ": " << #value << '\n'; return 1; } } while(0)
int main(int argc,char **argv) {
    CHECK(argc==2);
    char filename[]="/tmp/chagalllte-ion-XXXXXX";
    int fd=mkstemp(filename); unlink(filename);
    CHECK(fd>=0 && ftruncate(fd,16384)==0);
    CHECK(dup2(fd,200)==200);
    const C2MemoryUsage usage{C2MemoryUsage::CPU_READ|C2MemoryUsage::CPU_WRITE};
    const std::string test=argv[1];
    if(test=="opaque_handle") {
        { Allocation allocation(dup(fd),8192,static_cast<int>(0xc1234000u)); }
        CHECK(frees==1);
        { Allocation allocation(dup(fd),8192,-1); }
        CHECK(frees==1);
    } else if(test=="invalid_range") {
        Allocation allocation(dup(fd),8192,1);
        void *ptr=nullptr;
        CHECK(allocation.map(8192,1,usage,nullptr,&ptr)==C2_BAD_VALUE);
        CHECK(ptr==nullptr);
        CHECK(allocation.map(8190,3,usage,nullptr,&ptr)==C2_BAD_VALUE);
        CHECK(allocation.map(0,0,usage,nullptr,&ptr)==C2_BAD_VALUE);
    } else if(test=="overflow") {
        Allocation allocation(dup(fd),std::numeric_limits<size_t>::max(),1);
        void *ptr=nullptr;
        CHECK(allocation.map(1,std::numeric_limits<size_t>::max()-1,usage,nullptr,&ptr)==C2_BAD_VALUE);
        CHECK(ptr==nullptr);
    } else if(test=="failed_allocation") {
        Allocation allocation(-1,8192,-1,-ENOMEM);
        void *ptr=nullptr;
        CHECK(allocation.map(0,4096,usage,nullptr,&ptr)==allocation.status());
        CHECK(ptr==nullptr && ioctls==0);
    } else if(test=="shared_fd") {
        Allocation allocation(dup(fd),8192,1);
        void *first=nullptr,*second=nullptr;
        CHECK(allocation.map(3,100,usage,nullptr,&first)==C2_OK);
        CHECK(allocation.map(3,100,usage,nullptr,&second)==C2_OK);
        memset(first,0x5a,100);
        CHECK(memcmp(first,second,100)==0);
        CHECK(ioctls==0);
        CHECK(allocation.unmap(first,100,nullptr)==C2_OK);
        CHECK(allocation.unmap(second,100,nullptr)==C2_OK);
        CHECK(allocation.unmap(second,100,nullptr)==C2_NOT_FOUND);
    } else if(test=="concurrent_maps") {
        Allocation allocation(dup(fd),8192,1);
        std::atomic<int> failures{0};
        std::vector<std::thread> threads;
        for(int i=0;i<8;++i) threads.emplace_back([&] {
            for(int n=0;n<100;++n) {
                void *ptr=nullptr;
                if(allocation.map(7,512,usage,nullptr,&ptr)!=C2_OK) { ++failures; continue; }
                if(allocation.unmap(ptr,512,nullptr)!=C2_OK) ++failures;
            }
        });
        for(auto &thread:threads) thread.join();
        CHECK(failures==0 && ioctls==0);
    } else return 2;
    close(200); close(fd);
    return 0;
}
