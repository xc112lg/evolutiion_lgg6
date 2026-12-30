#define CHECK(value) do{if(!(value)){std::cerr<<"FAIL line "<<__LINE__<<": "<<#value<<'\n';return 1;}}while(0)
int main(int argc,char **argv){
    CHECK(argc==2);
    const std::string test=argv[1];
    FILE *file=tmpfile();CHECK(file);
    hwc_procs_t procs{callback};
    exynos5_hwc_composer_device_1_t device{&procs,fileno(file)};
    std::string data="1234567890123\n";
    if(test=="null_callback")procs.vsync=nullptr;
    else if(test=="null_procs")device.procs=nullptr;
    else if(test=="invalid_timestamp")data="invalid\n";
    else if(test=="empty")data="";
    else if(test!="valid")return 2;
    CHECK(write(device.vsync_fd,data.data(),data.size())==static_cast<ssize_t>(data.size()));
    handle_vsync_event(&device);
    if(test=="valid")CHECK(callbacks==1 && lastTimestamp==1234567890123LL);
    else CHECK(callbacks==0);
    fclose(file);
    return 0;
}
