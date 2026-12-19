#!/usr/bin/env bash
# Print timing summary from Quartus STA reports.
# Usage: print_timing.sh <sta_summary_file> [clock_summary_file]

set -euo pipefail

STA_FILE="${1:-}"
FMAX_FILE="${2:-}"

if [ -z "$STA_FILE" ] || [ ! -f "$STA_FILE" ]; then
  echo "=== Timing Summary ==="
  echo "  (sta.summary not found)"
  exit 1
fi

echo "=== Timing Summary ==="
echo ""

# Preserve PLL output identities in both the STA and Fmax tables.
clock_names='
  function short_clock(c) {
    if (c ~ /sys_pll/) {
      if (c ~ /general\[0\]/) return "clk_gba_6x"
      if (c ~ /general\[1\]/) return "clk_sdram_phase"
      if (c ~ /general\[2\]/) return "clk_vid"
      if (c ~ /general\[3\]/) return "clk_vid_90"
      if (c ~ /general\[4\]/) return "clk_gba_native"
      if (c ~ /general\[5\]/) return "clk_gba_fast"
    }
    if (c ~ /audio_pll/ && c ~ /general\[0\]/) return "audio_pll"
    if (c ~ /audio_pll/ && c ~ /general\[1\]/) return "audio_pll_x2"
    sub(/^ic\|/, "", c)
    return c
  }
'

# A Quartus timing record consists of a Type, Slack and TNS line. Check every
# record, including recovery, removal and minimum pulse width.
awk "$clock_names"'
  BEGIN {
    checks[1]="Setup"; checks[2]="Hold"; checks[3]="Recovery"
    checks[4]="Removal"; checks[5]="Minimum Pulse Width"
    for (i = 1; i <= 5; i++) known[checks[i]] = 1
    split("gba_exec_native gba_exec_fast clk_gba_native clk_gba_fast clk_gba_6x sdram_clk clk_vid clk_74a bridge_spiclk audio_pll audio_pll_x2", required)
  }

  # Quartus closes the report with a divider. A truncated file can end
  # between two otherwise complete records in the final corner.
  /^---+[[:space:]]*$/ && records { complete = 1 }

  /^Type/ {
    if (record != "" || complete) invalid = 1
    record = $0
    corner = $0
    sub(/^Type *: */, "", corner)
    sub(/ Model .*/, "", corner)
    if (corner !~ /^(Slow|Fast) 1100mV (0C|85C)$/ ||
        split($0, parts, /\047/) != 3 || parts[2] == "" || parts[3] !~ /^[[:space:]]*$/)
      invalid = 1
    check = parts[1]
    sub(/^.* Model /, "", check)
    sub(/ +$/, "", check)
    if (!(check in known) || duplicate[check,corner,parts[2]]++) invalid = 1
    # Keep full PLL names here. The oscillator and its output counter
    # share a short display name in the pulse-width table.
    coverage[check,parts[2]]++
    clk = short_clock(parts[2])
    have_slack = 0
    next
  }

  /^Slack/ {
    sub(/^Slack *: */, "")
    if (record == "" || have_slack || $0 !~ /^[-+]?[0-9]+([.][0-9]+)?[[:space:]]*$/) invalid = 1
    slack = $0 + 0
    have_slack = 1
    next
  }

  /^TNS/ {
    sub(/^TNS *: */, "")
    if (record == "" || !have_slack || $0 !~ /^[-+]?[0-9]+([.][0-9]+)?[[:space:]]*$/) invalid = 1
    tns = $0 + 0
    if (slack < 0 || tns < 0) {
      printf "  %s\n  Slack %.3f ns, TNS %.3f ns\n", record, slack, tns
      failed = 1
    }
    if (records == 0 || tns < worst_tns) worst_tns = tns
    records++
    if (!seen[check,corner]++) corners[check]++
    timed[check,clk] = 1
    if (!(check in worst) || slack < worst[check]) {
      worst[check] = slack
      worst_clk[check] = clk
      worst_corner[check] = corner
    }
    if (check == "Setup" && (!(clk in ws) || slack < ws[clk])) {
      ws[clk] = slack
      ws_corner[clk] = corner
    }
    record = ""
  }

  END {
    if (invalid || record != "" || !complete) {
      print "  Missing, incomplete or malformed timing data."
      exit 1
    }
    # The Cyclone V project analyzes fast and slow models at 0 C and 85 C.
    for (i = 1; i <= 5; i++) {
      k = checks[i]
      if (corners[k] < 4) {
        printf "  Incomplete %s timing data (%d of 4 corners).\n", k, corners[k]
        failed = 1
      } else {
        printf "  %-26s %+8.3f ns  %-16s (%s)\n", k " worst", worst[k], worst_clk[k], worst_corner[k]
      }
    }
    for (key in coverage) {
      if (coverage[key] != 4) {
        split(key, fields, SUBSEP)
        printf "  Incomplete %s coverage for %s (%d of 4 corners).\n", fields[1], fields[2], coverage[key]
        failed = 1
      }
    }
    # A removed clock can disappear from every corner simultaneously.
    for (i = 1; i <= 2; i++)
      for (j in required)
        if (!timed[checks[i],required[j]]) {
          printf "  Missing %s clock in %s.\n", required[j], checks[i]
          failed = 1
        }
    printf "  %-26s %+8.3f ns\n", "TNS worst", worst_tns
    printf "\n  Per-clock worst setup:\n"
    for (c in ws)
      printf "    %-16s %+8.3f ns  (%s)\n", c, ws[c], ws_corner[c]
    if (failed) {
      print "\n  *** TIMING NOT MET ***"
      exit 1
    }
    printf "\n  Timing met across %d checks.\n", records
  }
' "$STA_FILE"

if [ -n "$FMAX_FILE" ] && [ -f "$FMAX_FILE" ]; then
  echo ""
  echo "  Fmax by clock domain:"
  awk -F";" "$clock_names"'
    /MHz/ && NF >= 4 {
      fmax = $2; gsub(/^ +| +$/, "", fmax)
      clock = $4; gsub(/^ +| +$/, "", clock)
      printf "    %-16s %s\n", short_clock(clock), fmax
    }
  ' "$FMAX_FILE"
fi

REPORT_DIR="$(dirname "$STA_FILE")"
if [ -n "$FMAX_FILE" ] && [ -f "$FMAX_FILE" ]; then
  REPORT_DIR="$(dirname "$FMAX_FILE")"
fi

print_path_report_worst() {
  local label="$1"
  local file="$2"

  [ -f "$file" ] || return 0

  awk -v label="$label" '
    /Report Timing: Found/ {
      found = 1
      paths = $0
      sub(/^.*Found /, "", paths)
      sub(/ .*/, "", paths)

      if (match($0, /Worst case slack is [-+0-9.]+/)) {
        slack = substr($0, RSTART, RLENGTH)
        sub(/^Worst case slack is /, "", slack)
        printf "    %-20s %+8.3f ns  (%s paths)\n", label, slack + 0, paths
      } else {
        printf "    %-20s %8s     (%s paths)\n", label, "n/a", paths
      }
      exit
    }

    END {
      if (!found)
        printf "    %-20s %s\n", label, "no summary found"
    }
  ' "$file"
}

if [ -f "$REPORT_DIR/ap_core.sta.cram0_output_setup.rpt" ] || \
   [ -f "$REPORT_DIR/ap_core.sta.cram0_input_setup.rpt" ] || \
   [ -f "$REPORT_DIR/ap_core.sta.cram0_output_hold.rpt" ] || \
   [ -f "$REPORT_DIR/ap_core.sta.cram0_input_hold.rpt" ]; then
  echo ""
  echo "  CRAM0 path reports:"
  print_path_report_worst "output setup" "$REPORT_DIR/ap_core.sta.cram0_output_setup.rpt"
  print_path_report_worst "input setup"  "$REPORT_DIR/ap_core.sta.cram0_input_setup.rpt"
  print_path_report_worst "output hold"  "$REPORT_DIR/ap_core.sta.cram0_output_hold.rpt"
  print_path_report_worst "input hold"   "$REPORT_DIR/ap_core.sta.cram0_input_hold.rpt"
fi

echo ""
