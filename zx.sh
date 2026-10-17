git clone https://github.com/LG-G6/scripts.git -b lineage-21
mkdir .repo/local_manifests
cp scripts/roomservice.xml .repo/local_manifests/
ls .repo/local_manifests/
curl -sf https://raw.githubusercontent.com/xc112lg/lg_releases/refs/heads/main/resync.sh | bash
source <(curl -sf https://raw.githubusercontent.com/xc112lg/scripts/refs/heads/lunaris/rbe8.sh)

source build/envsetup.sh
brunch h872

