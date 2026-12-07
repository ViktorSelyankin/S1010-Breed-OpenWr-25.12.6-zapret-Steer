#!/usr/bin/env bash
set -euo pipefail
umask 022

root=$(cd "$(dirname "$0")" && pwd)
target=${1:-s1010-breed}
out=$(realpath -m "${2:-$root/dist/$target}")
case "$target" in
    s1010-breed) profile=rostelecom_s1010-breed-web ;;
    s1010-stock) profile=rostelecom_s1010 ;;
    rt-fl-1-stock) profile=rostelecom_rt-fl-1 ;;
    *) echo "Use s1010-breed, s1010-stock, or rt-fl-1-stock" >&2; exit 2 ;;
esac
mkdir -p "$out"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/ib"
cp -a "$root/files" "$scratch/files"

fetch() {
    curl -fsSL --retry 3 "$1" -o "$scratch/$2"
    printf '%s  %s\n' "$3" "$scratch/$2" | sha256sum -c -
}

base=https://downloads.openwrt.org/releases/25.12.6/targets/ramips/mt7620
fetch "$base/openwrt-imagebuilder-25.12.6-ramips-mt7620.Linux-x86_64.tar.zst" imagebuilder.tar.zst bc43bf44422882a95381e1e2607074e650bcb53c93459d4bd6c573aa1e410729
fetch https://github.com/splify2/steer/releases/download/v2.4.6/steer-core-2.4.6-1_mipsel_24kc.apk steer-core-2.4.6-r1.apk 37a86fe7203c7380c674f63643174111c7c0508dd91439b57747d3b2b9a873ee
fetch https://github.com/splify2/splify2/releases/download/v26.11.7/luci-app-splify2-26.11.7-1_noarch.apk splify2-26.11.7-r1.apk fbe11e212ae0519c19d38922de5df6bce14aff635c353b5c027dbd3b0733e7f8
fetch https://github.com/remittor/zapret-openwrt/releases/download/v72.20260307/zapret_v72.20260307_mipsel_24kc.zip zapret.zip 40a01bdd9a851efc4f77277bf560d53aa3a282a2ce0883040f44b7f923d0db13
tar --zstd -xf "$scratch/imagebuilder.tar.zst" --strip-components=1 -C "$scratch/ib"
# Unprivileged APK installation avoids unsupported ownership operations in hosted workspaces.
sed -i 's/--initdb$/--initdb --usermode/' "$scratch/ib/Makefile"
sed -i 's|$(FAKEROOT) $(STAGING_DIR_HOST)/bin/apk|$(STAGING_DIR_HOST)/bin/apk|' "$scratch/ib/include/rootfs.mk"
cp "$scratch"/*.apk "$scratch/ib/packages/"
unzip -jo "$scratch/zapret.zip" 'apk/*.apk' -d "$scratch/ib/packages"
if [[ $target == s1010-breed ]]; then
    bash "$root/breed/prepare-breed-imagebuilder.sh" "$scratch/ib" "$scratch/files"
fi

make -C "$scratch/ib" image PROFILE="$profile" \
    PACKAGES='steer-core splify2 zapret luci-app-zapret luci-light px5g-mbedtls luci-i18n-base-ru ppp ppp-mod-pppoe' \
    FILES="$scratch/files" DISABLED_SERVICES='steer zapret splify2-recheck splify2-events' \
    2>&1 | tee "$out/build.log"

prefix="$scratch/ib/bin/targets/ramips/mt7620/openwrt-25.12.6-ramips-mt7620-$profile"
test -s "$prefix-squashfs-sysupgrade.bin" || { echo "ImageBuilder produced no sysupgrade for $target" >&2; exit 1; }
for pkg in steer-core splify2 zapret luci-app-zapret luci-base ppp-mod-pppoe; do
    grep -q "^$pkg - " "$prefix.manifest"
done
cp "$prefix-squashfs-sysupgrade.bin" "$prefix.manifest" "$out/"
if [[ $target == s1010-breed ]]; then
    python3 "$root/breed/audit-breed-image.py" "$prefix-squashfs-sysupgrade.bin"
    python3 "$root/breed/wrap-breed-web.py" "$prefix-squashfs-sysupgrade.bin" "$out/openwrt-s1010-breed-r1337-zapret-web.bin"
fi
(cd "$out" && sha256sum -- *.bin > SHA256SUMS)
