#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

# 1. Unit test for font_loader_control
iverilog -g2012 -Wall -s font_loader_control_tb -o "$out/unit.vvp" \
    rtl/font_loader_control.sv tests/font_loader_control_tb.sv
vvp "$out/unit.vvp"

# 2. Full MiSTer wrapper + hps_io integration test
printf '`define BUILD_DATE "test"\n' > "$out/build_id.v"
sed -e 's/parameter CONF_STR, STRLEN)/parameter CONF_STR = "", STRLEN = 1)/' \
    -e 's/parameter CONF_STR,/parameter CONF_STR = "",/' MiSTer/sys/hps_io.sv > "$out/hps_io.sv"
iverilog -g2012 -DZET98_DISK_ACTIVITY -DZET98_RAW_IDE -Wall -I "$out" -s mister_font_loader_tb -o "$out/integ.vvp" \
    "$out/hps_io.sv" MiSTer/sys/math.sv MiSTer/sys/video_freak.sv rtl/video_output.sv \
    rtl/boot_media_control.sv rtl/font_loader_control.sv rtl/video_config_snapshot.sv \
    rtl/pc98_video_scale.sv rtl/storage_activity.sv rtl/lcd_mono.sv rtl/audio_decimator.sv \
    rtl/snac_psx_pad.sv rtl/stick_mouse.sv rtl/pc98_artic.sv rtl/storage/pc98_ide.sv \
    rtl/storage/pc98_atapi.sv rtl/storage/pc98_image_bridge.sv rtl/storage/pc98_floppy_images.sv \
    rtl/storage/pc98_hdi_image.sv Zet98/MiSTer/Zet98.sv tests/mister_font_loader_tb.sv
vvp "$out/integ.vvp"

# 3. Negative control: removing the 288,768B clamp must be rejected.
sed 's/wire font_in_range = (ioctl_addr < FONT_SIZE);/wire font_in_range = 1'\''b1;/' \
    rtl/font_loader_control.sv > "$out/no-clamp.sv"
if cmp -s rtl/font_loader_control.sv "$out/no-clamp.sv"; then
    echo 'FAIL: negative control patch did not change source' >&2; exit 1
fi
iverilog -g2012 -Wall -s font_loader_control_tb -o "$out/no-clamp.vvp" \
    "$out/no-clamp.sv" tests/font_loader_control_tb.sv
if vvp "$out/no-clamp.vvp" > "$out/no-clamp.log" 2>&1; then
    echo 'FAIL: unclamped font loader passed' >&2; exit 1
fi
grep -q 'Out-of-range or ignored write asserted LDR_WR' "$out/no-clamp.log" || {
    cat "$out/no-clamp.log"; exit 1
}
echo 'PASS: unclamped font loader rejected'
