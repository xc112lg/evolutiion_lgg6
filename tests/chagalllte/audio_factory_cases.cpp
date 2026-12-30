#define CHECK(value) do{if(!(value)){std::cerr<<"FAIL line "<<__LINE__<<": "<<#value<<'\n';return 1;}}while(0)
int main(int argc,char **argv){
    CHECK(argc==2);
    const std::string test=argv[1];
    for(int version:{60,70,71,100}) for(int iface:{1,2}) available.insert({iface,version});
    if(test=="newest"){
        CHECK(createPreferredImpl(true)==reinterpret_cast<void *>(100));
        CHECK(attempts.size()==1);
    }else if(test=="null_factory_fallback"){
        nullFactories={100};
        CHECK(createPreferredImpl(true)==reinterpret_cast<void *>(71));
        CHECK(closes==1);
    }else if(test=="missing_library_fallback"){
        missingLibraries={100,71};
        CHECK(createPreferredImpl(true)==reinterpret_cast<void *>(70));
    }else if(test=="shared_version"){
        available.erase({1,100});available.erase({2,100});available.erase({2,71});
        missingLibraries={71};
        CHECK(createPreferredImpl(true)==reinterpret_cast<void *>(70));
        CHECK(attempts==std::vector<int>{70});
    }else if(test=="all_unavailable"){
        available.clear();
        CHECK(createPreferredImpl(false)==nullptr && attempts.empty());
    }else if(test=="all_null"){
        nullFactories={100,71,70,60};
        CHECK(createPreferredImpl(false)==nullptr && closes==4);
    }else return 2;
    return 0;
}
