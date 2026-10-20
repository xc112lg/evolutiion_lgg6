erm -rf .repo/local_manifests/
rm -rf device/lge vendor/lineage-priv/keys
rm -rf vendor/lge/ kernel/lge/msm8996
rm -rf hardware/qcom-caf/msm8996
rm -rf hardware/qcom-caf/common build/soong

#rm -rf out/target/product/*/obj/KERNEL_OBJ

#repo init -u https://github.com/crdroidandroid/android.git -b 16.0 --depth=1 --git-lf
repo init -u https://github.com/Evolution-X/manifest -b cnb --git-lfs --depth=1 
#repo init -u https://github.com/crdroidandroid/android.git -b 15.0 --git-lfs --depth=1
git clone https://github.com/xc112lg/local_manifests --depth 1 -b a18 .repo/local_manifests
# repo sync -c -j64 --force-sync --no-clone-bundle --optimized-fetch  --no-tags >/dev/null 2>&1
# /opt/crave/resync.sh
curl -sf https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/resync.sh | bash
export WITH_GMS=false
export TARGET_USES_PICO_GAPPS=true
export BUILD_BCR=false
#export TARGET_INCLUDE_VIPERFX=true
export TARGET_ENABLE_BLUR=true
#export WITH_ADB_INSECURE=true


#grep -q 'errno != EINVAL && errno != ENOSYS' bionic/libc/upstream-openbsd/android/include/arc4random.h && echo "already applied, skipping" || curl -sL https://raw.githubusercontent.com/xc112lg/evolutiion_lgg6/refs/heads/main/arc4random_wipeonfork1.patch | patch -p1

sed -i '$a -include vendor/lineage-priv/keys/keys.mk' device/lge/msm8996-common/msm8996.mk

#perl -0777 -pi -e 's/^cc_prebuilt_library_shared \{\n\tname: "libwifi-hal-ctrl",.*?\n\}\n\n?//ms' vendor/lge/msm8996-common/Android.bp

# sed -i 's/libbinder-v32/libbinder/g; s/libprotobuf-cpp-lite-v29/libprotobuf-cpp-lite/g' vendor/lge/msm8996-common/Android.bp

# sed -i '/name: "libkeystore_binder",/,/^}$/{
#   s/prefer: true,/prefer: true,\n\tcheck_elf_files: false,/
# }' vendor/lge/msm8996-common/Android.bp


# sed -i '/name: "libwvdrmengine",/,/^}$/{
#   s/prefer: true,/prefer: true,\n\tcheck_elf_files: false,/
# }' vendor/lge/msm8996-common/Android.bp

# sed -i '/name: "libwvhidl",/,/^}$/{
#   s/prefer: true,/prefer: true,\n\tcheck_elf_files: false,/
# }' vendor/lge/msm8996-common/Android.bp


# sed -i '/LOCAL_MODULE       := init.radio.sh/,/include \$(BUILD_PREBUILT)/{
#   s/LOCAL_VENDOR_MODULE    := true/LOCAL_VENDOR_MODULE    := true\nLOCAL_CHECK_ELF_FILES := false/
# }' device/lge/g6-common/rootdir/Android.mk



grep -q '^[[:space:]]*# props\.append("ro\.adb\.secure=1")' build/soong/scripts/gen_build_prop.py ||
sed -i 's/^\([[:space:]]*\)props\.append("ro\.adb\.secure=1")/\1# props.append("ro.adb.secure=1")/' build/soong/scripts/gen_build_prop.py
#cat build/soong/scripts/gen_build_prop.py

export WITH_ADB_INSECURE=true
source <(curl -sf https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/blur.sh)

sed -i '/# Add wlan to PRODUCT_SOONG_NAMESPACES/,/hardware\/qcom-caf\/wlan\/qcwcn/{
  /# Add wlan to PRODUCT_SOONG_NAMESPACES/i\
ifeq ($(BOARD_WLAN_DEVICE),qcwcn)
  /hardware\/qcom-caf\/wlan\/qcwcn$/a\
endif
}' hardware/qcom-caf/common/BoardConfigQcom.mk

# if grep -q 'debug.SetMemoryLimit(40 \* 1024 \* 1024 \* 1024)' build/soong/cmd/soong_build/main.go; then
#     echo "Soong memory limit patch already applied, skipping."
# else
#     curl -Ls https://github.com/yaap-17-stone/build_soong/commit/f9c27b0b9298f6eeee9a850346e0a646c3eaeb87.patch | \
#         git -C build/soong am
# fi


if grep -q 'debug.SetMemoryLimit(55 \* 1024 \* 1024 \* 1024)' build/soong/cmd/soong_build/main.go; then
    echo "Soong memory limit patch already applied, skipping."
else
    curl -Ls https://github.com/xc112lg/build_soong/commit/79778bd182d3d06aadf8be9e6d8b3abae15bdb77.patch | \
        git -C build/soong am
fi

# export ANDROID_JAVA_HOME="$PWD/prebuilts/jdk/jdk21/linux-x86"
# export JAVA_HOME="$ANDROID_JAVA_HOME"
# export PATH="$JAVA_HOME/bin:$PATH"
# [ -x "$JAVA_HOME/bin/java" ] || { echo "JDK21 missing: $JAVA_HOME"; exit 1; }
# sudo update-alternatives --install /usr/bin/java java "$JAVA_HOME/bin/java" 2100
# sudo update-alternatives --set java "$JAVA_HOME/bin/java"
# hash -r




source build/envsetup.sh


lunch lineage_h872-cp2a-eng

export JAVA_HOME=$PWD/prebuilts/jdk/jdk21/linux-x86
export PATH=$JAVA_HOME/bin:$PATH
# export PATH="$PWD/prebuilts/jdk/jdk21/linux-x86/bin:$PATH"
# hash -r
# java -version 2>&1 | head -1
#lunch lineage_h872-bp4a-userdebug
# breakfast h872
m evolution

# brunch h872
#m bacon



#lunch lineage_h870d-bp4a-userdebug
#make installclean
#make clean # one time
#m bacon
#m evolution

#curl -sf https://raw.githubusercontent.com/xc112lg/evolutiion_lgg6/refs/heads/main/upevo.sh  | bash >/dev/null 2>&1
curl -sf https://raw.githubusercontent.com/xc112lg/testonly/refs/heads/main/testevo.sh  | bash >/dev/null 2>&1

#curl -sf https://raw.githubusercontent.com/xc112lg/evolutiion_lgg6/refs/heads/main/upkernel.sh  | bash
