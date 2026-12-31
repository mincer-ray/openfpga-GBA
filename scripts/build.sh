#!/usr/bin/env bash
# Usage: scripts/build.sh [full|sensor]   (default: both, one after the other)
#   full    bitstream.rbf_r: every game except the ones below
#   sensor  sensor.rbf_r: EverDrive GBA PRO tilt/gyro, no RTC, no link cable
# loader/loader.bin picks one of them by game code.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

RBF="$PROJECT_DIR/src/fpga/build/output_files/ap_core.rbf"
RBF_R="$PROJECT_DIR/pkg/Cores/mincer_ray.GBA/bitstream.rbf_r"

SENSOR_SEED=6
WHAT="${1:-all}"

mkdir -p "$PROJECT_DIR/build_output"
cp "$PROJECT_DIR/loader/loader.bin" "$PROJECT_DIR/pkg/Cores/mincer_ray.GBA/loader.bin"

if [[ "$WHAT" != sensor ]]; then
echo "=== Starting Quartus build via Docker ==="
docker run --rm \
  -v "$PROJECT_DIR":/build \
  -w /build \
  raetro/quartus:21.1 \
  quartus_sh -t generate.tcl

# Quartus can exit successfully with timing violations. Keep the last passing
# package intact until the full multicorner report passes.
echo ""
"$SCRIPT_DIR/print_timing.sh" \
  "$PROJECT_DIR/src/fpga/build/output_files/ap_core.sta.summary" \
  "$PROJECT_DIR/build_output/reports/ap_core.sta.clock_summary.rpt" \
  | tee "$PROJECT_DIR/build_output/timing.txt"

echo "=== Timing passed, reversing bitstream ==="
python3 "$SCRIPT_DIR/reverse_bitstream.py" "$RBF" "$RBF_R"
echo "Bitstream: $RBF_R"
fi

if [[ "$WHAT" != full ]]; then
# The same sources in a scratch copy, with the sensor switch and its own seed.
WORK="$PROJECT_DIR/build_output/sensor"
QSF="$WORK/src/fpga/build/ap_core.qsf"
SENSOR_R="$PROJECT_DIR/pkg/Cores/mincer_ray.GBA/sensor.rbf_r"
rm -rf "$WORK"
mkdir -p "$WORK"
(cd "$PROJECT_DIR" && tar --exclude=db --exclude=incremental_db --exclude=output_files \
    -cf - src scripts generate.tcl) | (cd "$WORK" && tar -xf -)
sed "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $SENSOR_SEED/" "$QSF" > "$QSF.new"
echo 'set_global_assignment -name VERILOG_MACRO "GBA_SENSOR=1"' >> "$QSF.new"
mv "$QSF.new" "$QSF"
echo "=== Starting Quartus build of the sensor bitstream ==="
docker run --rm -v "$WORK":/build -w /build raetro/quartus:21.1 quartus_sh -t generate.tcl
"$SCRIPT_DIR/print_timing.sh" "$WORK/src/fpga/build/output_files/ap_core.sta.summary" \
  | tee "$PROJECT_DIR/build_output/timing_sensor.txt"
python3 "$SCRIPT_DIR/reverse_bitstream.py" "$WORK/src/fpga/build/output_files/ap_core.rbf" "$SENSOR_R"
echo "Bitstream: $SENSOR_R"
fi
echo "=== Done! ==="
