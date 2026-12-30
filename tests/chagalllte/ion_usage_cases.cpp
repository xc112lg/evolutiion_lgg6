int main(int argc,char **argv){
    if(argc!=2)return 2;
    bool configured=std::string(argv[1])=="configured";
    if(configured){
        properties["ro.com.android.media.swcodec.ion.heapmask"]=1;
        properties["ro.com.android.media.swcodec.ion.flags"]=3;
        properties["ro.com.android.media.swcodec.ion.align"]=4096;
    }
    C2P<C2StoreIonUsageInfo> usage;
    setIonUsage(false,usage);
    if(usage.value.heapMask!=(configured?1:-1) || usage.value.allocFlags!=(configured?3:0) || usage.value.minAlignment!=(configured?4096u:0u)){
        std::cerr<<"ION usage properties ignored\n";return 1;
    }
    return 0;
}
