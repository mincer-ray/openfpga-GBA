#!/usr/bin/env bash
# Usage: ./scripts/seed_sweep.sh [start_seed] [end_seed]
# Keep attempts separate from the main build. Only select a bitstream that
# passed the same multicorner checks as scripts/build.sh for these sources.
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
first=${1:-1}
last=${2:-10}
if [[ ! $first =~ ^[1-9][0-9]*$ || ! $last =~ ^[1-9][0-9]*$ ]] || (( first > last )); then
    echo "Expected a positive, ascending seed range." >&2
    exit 1
fi

results="$project/build_output/seed_sweep"
mkdir -p "$results"
run="$(mktemp -d "$results/run.XXXXXXXX")"
work="$(mktemp -d "$results/work.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
qsf=src/fpga/build/ap_core.qsf

# Freeze the inputs once. The Tcl flow cleans the fitter database and can
# rewrite its QSF, so it only sees this scratch project.
(
    cd "$project"
    tar --exclude=db --exclude=incremental_db --exclude=output_files \
        -cf - src scripts generate.tcl
) | (cd "$work" && tar -xf -)
cp "$work/$qsf" "$run/original.qsf"
echo "Sweep reports at $run"

summary="$run/results.md"
printf 'Seed | Timing | Worst setup (ns) | Worst hold (ns) | SDRAM read (ns) | SDRAM write (ns) | ALMs\n' > "$summary"
printf '%s\n' '--- | --- | --- | --- | --- | --- | ---' >> "$summary"

sdram_slack() {
    awk '/Report Timing: Found [1-9][0-9]* .*Worst case slack is/ {
             if ($NF ~ /^-?[0-9]+[.][0-9]+$/) {print $NF; ok=1}
             exit
         } END {if (!ok) exit 1}' "$1"
}

best_seed=0
best_margin=-1
for ((seed = first; seed <= last; seed++)); do
    echo "Building seed $seed"
    dir="$run/seed_$seed"
    mkdir "$dir"
    cp "$run/original.qsf" "$work/$qsf"
    # Reusing a prior seed's result after a missing report is unsafe.
    rm -rf "$work/src/fpga/build/output_files" "$work/build_output/reports"
    docker run --rm -v "$work":/build -w /build raetro/quartus:21.1 \
        quartus_sh -t scripts/seed_sweep_build.tcl "$seed" 2>&1 | tee "$dir/build.log" | tail -20

    cp "$work"/src/fpga/build/output_files/ap_core.{sta.summary,fit.summary,rbf} "$dir/"
    cp "$work"/build_output/reports/ap_core.sta.*.rpt "$dir/"
    test -s "$dir/ap_core.rbf"
    timing=FAIL
    if "$work/scripts/print_timing.sh" "$dir/ap_core.sta.summary" > "$dir/timing.txt"; then
        timing=PASS
    fi
    read_slack=$(sdram_slack "$dir/ap_core.sta.sdram_read.rpt")
    write_slack=$(sdram_slack "$dir/ap_core.sta.sdram_write.rpt")
    setup=$(awk '/Setup worst/ {print $3}' "$dir/timing.txt")
    hold=$(awk '/Hold worst/ {print $3}' "$dir/timing.txt")
    alms=$(awk -F ' *: *' '/Logic utilization.*ALMs/ {split($2, a, " "); print a[1]}' "$dir/ap_core.fit.summary")
    echo "$seed | $timing | $setup | $hold | $read_slack | $write_slack | $alms" | tee -a "$summary"
    if [[ $timing == PASS ]]; then
        margin=$(awk -v r="$read_slack" -v w="$write_slack" 'BEGIN {print (r < w ? r : w)}')
        if awk -v m="$margin" -v best="$best_margin" 'BEGIN {exit !(m >= 0 && m > best)}'; then
            best_margin=$margin
            best_seed=$seed
        fi
    fi
done

if (( best_seed == 0 )); then
    echo "No passing seed. Project and previous best unchanged." | tee -a "$summary"
    cp "$summary" "$results/results.md"
    exit 1
fi

# Do not overwrite edits made during a long sweep.
cmp "$run/original.qsf" "$project/$qsf"
sed "s/^set_global_assignment -name SEED .*/set_global_assignment -name SEED $best_seed/" \
    "$run/original.qsf" > "$work/selected.qsf"
grep -qx "set_global_assignment -name SEED $best_seed" "$work/selected.qsf"
mkdir -p "$results/best"
cp "$run/seed_$best_seed/ap_core.rbf" "$work/best.rbf"
mv "$work/best.rbf" "$results/best/ap_core.rbf"
mv "$work/selected.qsf" "$project/$qsf"
echo "Selected seed $best_seed with $best_margin ns SDRAM margin. Reports at $run." | tee -a "$summary"
cp "$summary" "$results/results.md"
