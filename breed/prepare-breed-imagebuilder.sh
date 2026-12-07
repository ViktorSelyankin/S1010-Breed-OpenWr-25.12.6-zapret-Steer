#!/usr/bin/env bash
set -euo pipefail

project=$(cd "$(dirname "$0")/.." && pwd)
ib=$(realpath "${1:?ImageBuilder directory required}")
overlay=$(realpath "${2:?Overlay directory required}")
cd "$ib"
patch --batch --forward -p1 < "$project/breed/openwrt-breed.patch"

# ImageBuilder consumes prebuilt per-device kernels. Reuse its exact release
# kernel and tools, and regenerate only the appended device tree and uImage.
kdir=$(realpath build_dir/target-mipsel_24kc_musl/linux-ramips_mt7620)
linux="$kdir/linux-6.12.112"
host="$ib/staging_dir/host/bin"
dts="$ib/target/linux/ramips/dts"
device=mt7620a_rostelecom_s1010-breed-web
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

while read -r hash path; do
    mkdir -p "$scratch/headers/$(dirname "$path")"
    curl -fsSL --retry 3 "https://raw.githubusercontent.com/gregkh/linux/v6.12.112/include/$path" \
        -o "$scratch/headers/$path"
    printf '%s  %s\n' "$hash" "$scratch/headers/$path" | sha256sum -c -
done <<'HEADERS'
5423b3866877ead0920ec978b5b072f06087443033a72445b39faed8f288ddc1  dt-bindings/gpio/gpio.h
2f7ae2ec64f1b033e9c3d34d9128c0851f86cfffa010a890b46ac49aae4f17ea  dt-bindings/input/input.h
d947046ba0607ffb2954dd2d0641add3edeec92752e1dedf95913a81c5956492  dt-bindings/leds/common.h
b80e5fca567aca455c6a7ecd53cd162c49f8c774fc49543139333e2fc57dc74b  uapi/linux/input-event-codes.h
HEADERS
ln -s ../../uapi/linux/input-event-codes.h "$scratch/headers/dt-bindings/input/linux-event-codes.h"

compile_dtb() {
    local board="$1"
    cpp -nostdinc -x assembler-with-cpp -undef -D__DTS__ \
        -I "$scratch/headers" "$dts/$board.dts" -o "$scratch/$board.dts"
    "$linux/scripts/dtc/dtc" -I dts -O dtb -i "$dts" \
        -o "$scratch/$board.dtb" "$scratch/$board.dts"
}

# Validate both inputs against the shipped S1010 kernel before repacking.
compile_dtb mt7620a_rostelecom_s1010
cmp "$scratch/mt7620a_rostelecom_s1010.dtb" "$kdir/image-mt7620a_rostelecom_s1010.dtb"
tail -c +65 "$kdir/rostelecom_s1010-kernel.bin" > "$scratch/stock.lzma"
"$host/lzma" d "$scratch/stock.lzma" "$scratch/stock"
cat "$kdir/vmlinux" "$kdir/image-mt7620a_rostelecom_s1010.dtb" | cmp - "$scratch/stock"

compile_dtb "$device"
cat "$kdir/vmlinux" "$scratch/$device.dtb" > "$scratch/kernel"
"$host/lzma" e "$scratch/kernel" -lc1 -lp2 -pb2 "$scratch/kernel.lzma"
"$host/mkimage" -A mips -O linux -T kernel -C lzma \
    -a 0x80000000 -e 0x80000000 -n 'OpenWrt S1010 Breed' \
    -d "$scratch/kernel.lzma" "$kdir/rostelecom_s1010-breed-web-kernel.bin"

# ImageBuilder reads its profile list and base-files from the release archives.
sed -i 's/rostelecom_s1010$/rostelecom_s1010-breed-web/; s/rostelecom,s1010$/rostelecom,s1010-breed-web/' .targetinfo
rm -f .profiles.mk
base=target/linux/ramips/mt7620/base-files
for file in etc/board.d/01_leds etc/board.d/02_network lib/upgrade/platform.sh; do
    install -D -m 0755 "$base/$file" "$overlay/$file"
done
