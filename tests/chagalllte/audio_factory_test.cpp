#include <algorithm>
#include <array>
#include <cstddef>
#include <dlfcn.h>
#include <iostream>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <utility>
#include <vector>
template<class... T> void testLog(T...) {}
#define ALOGE(...) testLog(__VA_ARGS__)
#define ALOGW_IF(condition, ...) do { if (condition) testLog(__VA_ARGS__); } while (0)
struct AudioHalVersionInfo {
    enum class Type { AIDL,HIDL };
    Type type; int major,minor;
    AudioHalVersionInfo(Type t,int a,int b):type(t),major(a),minor(b){}
    Type getType() const {return type;}
    int getMajorVersion() const{return major;}
    int key() const{return type==Type::AIDL?100:major*10+minor;}
    std::string toVersionString() const{return type==Type::AIDL?"aidl":std::to_string(major)+"."+std::to_string(minor);}
    std::string toString() const{return toVersionString();}
    bool operator<(const AudioHalVersionInfo& o) const{return key()<o.key();}
};
static const std::array<AudioHalVersionInfo,4> sAudioHALVersions = {
    AudioHalVersionInfo(AudioHalVersionInfo::Type::AIDL,1,0),
    AudioHalVersionInfo(AudioHalVersionInfo::Type::HIDL,7,1),
    AudioHalVersionInfo(AudioHalVersionInfo::Type::HIDL,7,0),
    AudioHalVersionInfo(AudioHalVersionInfo::Type::HIDL,6,0),
};
static const std::map<AudioHalVersionInfo::Type,int> sDevicesHALInterfaces = {{AudioHalVersionInfo::Type::AIDL,1},{AudioHalVersionInfo::Type::HIDL,1}};
static const std::map<AudioHalVersionInfo::Type,int> sEffectsHALInterfaces = {{AudioHalVersionInfo::Type::AIDL,2},{AudioHalVersionInfo::Type::HIDL,2}};
static std::set<std::pair<int,int>> available;
static std::set<int> nullFactories,missingLibraries;
static std::vector<int> attempts;
static int selected,closes;
bool hasHalService(int iface,const AudioHalVersionInfo& v){return available.count({iface,v.key()});}
static void *fakeFactory(){return nullFactories.count(selected)?nullptr:reinterpret_cast<void *>(static_cast<uintptr_t>(selected));}
static void *test_dlopen(const char *name,int){
    std::string file(name);
    selected=file.find("aidl")!=std::string::npos?100:file.find("7.1")!=std::string::npos?71:file.find("7.0")!=std::string::npos?70:60;
    attempts.push_back(selected);
    return missingLibraries.count(selected)?nullptr:reinterpret_cast<void *>(1);
}
static void *test_dlsym(void *,const char *){return reinterpret_cast<void *>(&fakeFactory);}
static int test_dlclose(void *){++closes;return 0;}
static const char *test_dlerror(){return "test";}
#define dlopen test_dlopen
#define dlsym test_dlsym
#define dlclose test_dlclose
#define dlerror test_dlerror
// Actual createHalService and createPreferredImpl functions appended by runner.
