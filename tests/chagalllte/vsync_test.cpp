#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>
#include <unistd.h>
#define ALOGE(...) ((void)0)
struct hwc_procs_t {void (*vsync)(const hwc_procs_t *,int,int64_t);};
struct exynos5_hwc_composer_device_1_t {const hwc_procs_t *procs;int vsync_fd;};
static int callbacks;
static int64_t lastTimestamp;
void callback(const hwc_procs_t *,int,int64_t timestamp){++callbacks;lastTimestamp=timestamp;}
// Actual handle_vsync_event appended by runner.
