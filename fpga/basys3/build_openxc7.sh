#!/usr/bin/env bash
# Build the Basys 3 bitstream with open-source tools (openXC7: Yosys,
# nextpnr-xilinx, prjxray), the same design build.tcl builds with Vivado.
# Linux or WSL, from the project root:
#   bash fpga/basys3/build_openxc7.sh            build fpga/build/janus_basys3.bit
#   bash fpga/basys3/build_openxc7.sh program    build, then load it over USB
# The tools come from Apio's packages (pip install apio; apio install), plus
# the xc7a35tcpg236 chip database from the same openxc7 release in
# ~/.apio/packages/openxc7/chipdb. OXC7 and OSS override where they are.
# In WSL, hand the board over first: usbipd attach --wsl --busid <id>.
set -euo pipefail
OXC7="${OXC7:-$HOME/.apio/packages/openxc7}"
OSS="${OSS:-$HOME/.apio/packages/oss-cad-suite}"
export PATH="$OXC7/bin:$OSS/bin:$PATH"
PART=xc7a35tcpg236-1
DB="$OXC7/share/nextpnr/external/prjxray-db/artix7"
OUT=fpga/build
mkdir -p "$OUT"
python3 fpga/fpga_source.py "$OUT/janus_chip_fpga.v" > /dev/null

# nextpnr-xilinx reads pin and clock constraints only. The divided 25 MHz
# clock is a net there, not a generated clock; the false paths do not apply,
# since it does not time the pins.
grep -vE "create_generated_clock|set_false_path|CFGBVS|CONFIG_VOLTAGE|BITSTREAM" \
    fpga/basys3/basys3.xdc > "$OUT/basys3_openxc7.xdc"
echo "create_clock -period 40.00 [get_nets clk25]" >> "$OUT/basys3_openxc7.xdc"

yosys -q -l "$OUT/yosys.log" -p "read_verilog $OUT/janus_chip_fpga.v src/janus_hart.v \
    fpga/basys3/uart_spi_bridge.v fpga/basys3/janus_basys3.v;
    synth_xilinx -flatten -abc9 -arch xc7 -top janus_basys3; write_json $OUT/janus_basys3.json"
nextpnr-xilinx --chipdb "$OXC7/chipdb/xc7a35tcpg236.bin" --xdc "$OUT/basys3_openxc7.xdc" \
    --json "$OUT/janus_basys3.json" --fasm "$OUT/janus_basys3.fasm" > "$OUT/nextpnr.log" 2>&1
grep -E "Max frequency for clock" "$OUT/nextpnr.log" | tail -2 | sed 's/^Info: *//'
grep -E "SLICE_LUTX|SLICE_FFX" "$OUT/nextpnr.log" | tail -2 | sed 's/^Info: *//'
fasm2frames --part $PART --db-root "$DB" "$OUT/janus_basys3.fasm" > "$OUT/janus_basys3.frames"
xc7frames2bit --part_file "$DB/$PART/part.yaml" --part_name $PART \
    --frm_file "$OUT/janus_basys3.frames" --output_file "$OUT/janus_basys3.bit"
echo "wrote $OUT/janus_basys3.bit"
if [ "${1:-}" = program ]; then
    openFPGALoader -b basys3 "$OUT/janus_basys3.bit"
fi
