#include <cstdint>
#include <iostream>
#include <map>
#include <string>
#define ALOGD(...) ((void)0)
static std::map<std::string,int32_t> properties;
namespace base {
int32_t GetIntProperty(const char *name,int32_t fallback){auto it=properties.find(name);return it==properties.end()?fallback:it->second;}
uint32_t GetUintProperty(const char *name,uint32_t fallback){auto it=properties.find(name);return it==properties.end()?fallback:static_cast<uint32_t>(it->second);}
}
struct C2R {static C2R Ok(){return {};}};
struct C2StoreIonUsageInfo {int32_t heapMask=0,allocFlags=0;uint32_t minAlignment=0;};
template<class T> struct C2P {T value;T &set(){return value;}};
// Actual setIonUsage function appended by runner.
