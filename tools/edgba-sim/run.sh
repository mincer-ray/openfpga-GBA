#!/usr/bin/env bash
# Simulate the EverDrive sensor support in Docker (Icarus Verilog, GHDL).
#   tb_edgba.sv      edgba_bridge against the behavioural EverDrive model
#   tb_cart_path.sv  guest accesses through memorymux_extern to the same model
#   tb_serial_unplugged.vhd  the link-less sensor build against the stock block without a cable
# Usage: run.sh [bridge|path|serial]   (default: both, plus the path without the RTC)
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
docker image inspect edgba-sim >/dev/null 2>&1 || docker build -q -t edgba-sim "$DIR"
sim() { docker run --rm -e GENERIC="${GENERIC:-}" -v "$DIR":/sim:ro -v "$DIR/../../src/fpga":/src:ro edgba-sim bash -c "set -e; cd /tmp; $1"; }
bridge() {
    sim 'iverilog -g2012 -I/sim -o tb.vvp /sim/tb_edgba.sv /src/core/edgba_bridge.sv; vvp -n tb.vvp' \
        | grep -E "ok:|FAIL|DONE|TIMEOUT|ERROR"
}
path() {
    sim 'G1=/src/gba
ghdl -a --std=08 -frelaxed --work=mem $G1/SyncFifo.vhd
ghdl -a --std=08 -frelaxed $G1/proc_bus_gba.vhd $G1/reg_savestates.vhd $G1/memorymux_extern.vhd $G1/gba_gpioRTCSolarGyro.vhd /sim/cart_path.vhd
ghdl synth --std=08 -frelaxed --out=verilog ${GENERIC:+"$GENERIC"} cart_path > cart_path.v
iverilog -g2012 -I/sim -o tb.vvp /sim/tb_cart_path.sv cart_path.v /src/core/edgba_bridge.sv; vvp -n tb.vvp '"${1:-}" 2>&1 \
        | grep -E "ok:|FAIL|DONE|TIMEOUT|ERROR|error|====" 
}
serial() {   # SEED
    sim 'G=/src/gba; ghdl -a --std=08 -frelaxed $G/proc_bus_gba.vhd $G/reggba_serial.vhd $G/gba_serial_normal.vhd \
$G/gba_serial_joybus.vhd $G/gba_serial.vhd /sim/tb_serial_unplugged.vhd
ghdl -e --std=08 -frelaxed tb_serial_unplugged; ./tb_serial_unplugged -gseed='"$1" 2>&1 \
        | grep -oE "serial: .*|FAIL.*|DONE.*|read .*|link pins.*|irq/wake.*|.*[^n] error.*"
}
case "${1:-all}" in
    serial) for s in 1 2 3 4; do serial $s & done; wait ;;
    bridge) bridge ;;
    path) path; path +ff ;;
    *) out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
       bridge > "$out/1" & path > "$out/2" & path +ff > "$out/3" & GENERIC="-grtc_enable='0'" path > "$out/4" &
       for s in 1 2 3 4; do serial $s > "$out/s$s" & done; wait
       cat "$out"/*; [ "$(grep -h "DONE fails=0" "$out"/* | wc -l)" -eq 8 ] ;;
esac
