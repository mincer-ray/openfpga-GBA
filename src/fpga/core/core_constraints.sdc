#
# user core constraints
#
# put your clock groups in here as well as any net assignments
#

# ============================================================
# SDRAM Timing Constraints
# ============================================================
# SDRAM: AS4C32M16MSA-6BIN (512 Mbit, 166 MHz max, -6 speed grade)
# dram_clk is DDR-forwarded from PLL outclk_1 (~248° phase, 6831 ps).
#
# Write path (FPGA → SDRAM):
#   tDS = 2.0 ns  (data/address/command setup to CLK)
#   tDH = 1.0 ns  (data/address/command hold after CLK)
#
# Read path (SDRAM → FPGA), CAS latency 3:
#   tAC = 5.5 ns  (allow another 0.5 ns for the read path)
#   tOH = 2.5 ns  (output hold from CLK, min)

# Generated clock on SDRAM CLK output pin
# IMPORTANT: This must be defined BEFORE set_clock_groups below,
# so the fitter knows about sdram_clk during timing-driven optimization.
create_generated_clock -name sdram_clk \
  -source [get_pins {ic|mp1|mf_pllbase_inst|sys_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}] \
  [get_ports {dram_clk}]

# The mux has two legal execution modes. Define clocks only on its gated
# output, so the running 74.25MHz startup input cannot propagate into the
# console's execution STA. Console reset remains asserted during bootstrap;
# the mux's own selector logic still sees its real input clocks.
set ff_native_clock_name {ic|mp1|mf_pllbase_inst|sys_pll_i|general[4].gpll~PLL_OUTPUT_COUNTER|divclk}
set ff_fast_clock_name {ic|mp1|mf_pllbase_inst|sys_pll_i|general[5].gpll~PLL_OUTPUT_COUNTER|divclk}
set ff_execution_clock_pin [get_pins {ic|ff_clock_mux|sd1|outclk}]
if {[get_collection_size $ff_execution_clock_pin] != 1} {
    error "Expected exactly one ff_clock_mux output timing pin"
}
create_generated_clock -name gba_exec_native \
    -source [get_pins $ff_native_clock_name] \
    -master_clock [get_clocks $ff_native_clock_name] -divide_by 1 \
    $ff_execution_clock_pin
create_generated_clock -name gba_exec_fast -add \
    -source [get_pins $ff_fast_clock_name] \
    -master_clock [get_clocks $ff_fast_clock_name] -divide_by 1 \
    $ff_execution_clock_pin
# Only alternate clocks on this one physical output are exclusive. Never
# exclude the PLL source clocks: fixed-native RTC/turbo run during fast mode.
# Mode changes drain/pause execution and qualify the new cadence before run.
set_clock_groups -physically_exclusive \
    -group {gba_exec_native} -group {gba_exec_fast}

# Clock groups: sys_pll outputs 0, 1, 4 and 5 are phase-related (same VCO),
# so they belong in the SAME group. Output 1 (clk_sys_90, ~248° phase)
# is DDR-forwarded to the SDRAM CLK pin via altddio_out in the IOE.
# sdram_clk (generated on dram_clk port) is derived from general[1]
# and must be in the same group.
# The GBA split clocks (6x service and 1x execution) plus SDRAM phase are
# kept related for timing analysis. Video outputs cross through a framebuffer.
# All six core clocks now come from
# a single fPLL (sys_pll_i), freeing the second fPLL for SDRAM phase tuning.
# Video outputs (general[2], general[3]) cross through a framebuffer to
# the sys_clk domain, so they are treated as asynchronous.
set_clock_groups -asynchronous \
 -group { bridge_spiclk } \
 -group { clk_74a } \
 -group { clk_74b } \
 -group { ic|mp1|mf_pllbase_inst|sys_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk \
          ic|mp1|mf_pllbase_inst|sys_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk \
          ic|mp1|mf_pllbase_inst|sys_pll_i|general[4].gpll~PLL_OUTPUT_COUNTER|divclk \
          ic|mp1|mf_pllbase_inst|sys_pll_i|general[5].gpll~PLL_OUTPUT_COUNTER|divclk \
          gba_exec_native gba_exec_fast sdram_clk } \
 -group { ic|mp1|mf_pllbase_inst|sys_pll_i|general[2].gpll~PLL_OUTPUT_COUNTER|divclk } \
 -group { ic|mp1|mf_pllbase_inst|sys_pll_i|general[3].gpll~PLL_OUTPUT_COUNTER|divclk } \
 -group { ic|audio_out|audio_pll|mf_audio_pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk \
          ic|audio_out|audio_pll|mf_audio_pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk }

derive_clock_uncertainty

# Write path: output delay for all SDRAM outputs relative to sdram_clk
set_output_delay -clock sdram_clk -max 2.0 \
  [get_ports {dram_a[*] dram_ba[*] dram_dq[*] dram_dqm[*] dram_ras_n dram_cas_n dram_we_n dram_cke}]
set_output_delay -clock sdram_clk -min -1.0 \
  [get_ports {dram_a[*] dram_ba[*] dram_dq[*] dram_dqm[*] dram_ras_n dram_cas_n dram_we_n dram_cke}]

# Read path: input delay for DQ relative to sdram_clk
# tAC = 5.5 ns max (CL=3), with 0.5 ns extra margin
# tOH = 2.5 ns min (output hold from CLK)
set_input_delay -clock sdram_clk -max 6.0 [get_ports {dram_dq[*]}]
set_input_delay -clock sdram_clk -min 2.5 [get_ports {dram_dq[*]}]

# ============================================================
# CRAM0 Timing Constraints
# ============================================================
# Cellular PSRAM is used in asynchronous multiplexed-address mode:
#   - clk_sys launches the CRAM control/address/data pins.
#   - cram0_clk is held low.
#   - ADV# latches address/CE after a minimum two-cycle latch phase.
#
# External latch requirements from the CRAM async interface:
#   tAVS = 5 ns  (address setup before ADV# high)
#   tCVS = 7 ns  (CE# setup before ADV# high)
#   tAVH = 2 ns  (address hold after ADV# high)
#
# The controller keeps address/CE/ADV active for at least two clk_sys cycles
# before ADV# rises, then holds address DQ for one more clk_sys cycle. These
# constraints are FPGA-side timing budgets that keep CRAM paths visible to
# TimeQuest; they are not a full external-memory timing model with board/package
# delay and relative pin-to-pin analysis.
# Budget each FPGA output path against the external requirement it participates in.
set clk_sys_clock [get_clocks {ic|mp1|mf_pllbase_inst|sys_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}]

# The selector adds about 1.45 ns of measured clock skew on the
# execution-to-service crossings. Give placement and routing additional
# setup margin on that direction. Sign-off uses the actual routed clocks
# and the full device uncertainty derived above in all operating corners.
if {$::quartus(nameofexecutable) eq "quartus_fit"} {
    # Reserve 0.45 ns beyond the selector skew for CPU decode to fill_veto
    # (306 ps setup miss). The falling-edge save bank saw 1.89 ns skew.
    set_clock_uncertainty -setup -add -from [get_clocks {gba_exec_native gba_exec_fast}] -rise_to $clk_sys_clock 1.900
    set_clock_uncertainty -setup -add -from [get_clocks {gba_exec_native gba_exec_fast}] -fall_to $clk_sys_clock 1.900
    # Reserve routing margin for the refresh and fast-forward fill
    # inhibit paths into the SDRAM command pins.
    set_clock_uncertainty -setup -add -rise_from $clk_sys_clock -rise_to $clk_sys_clock 0.850
    # Rising-edge returns include the serial snapshots and the Flash ID
    # check that enables the state address counter. The latter missed
    # setup by 500 ps at slow 85 C. Reserve another 750 ps in the fitter.
    set_clock_uncertainty -setup -add -rise_from $clk_sys_clock -rise_to [get_clocks {gba_exec_native gba_exec_fast}] 2.000
    # The serial readback crosses in the reverse direction. The half-cycle
    # stage needs setup margin and the rising-edge bank needs hold margin.
    # Reserve both during implementation, then verify all actual delays.
    set_clock_uncertainty -setup -add -fall_from $clk_sys_clock -rise_to [get_clocks {gba_exec_native gba_exec_fast}] 0.350
    # Short returns include the ROM cache and the physical Flash bank
    # bit feeding the state payload (35 ps hold miss at fast 0 C).
    set_clock_uncertainty -hold -add -enable_same_physical_edge -rise_from $clk_sys_clock -rise_to [get_clocks {gba_exec_native gba_exec_fast}] 0.900
    # The fixed native turbo counter feeds the muxed joypad registers.
    # Fast 0 C saw a 3 ps hold miss on B and just 2 ps of margin on A.
    # Ask the fitter for extra routing delay on these coincident edges.
    set_clock_uncertainty -hold -add -enable_same_physical_edge -rise_from [get_clocks $ff_native_clock_name] -rise_to [get_clocks {gba_exec_native gba_exec_fast}] 0.300
    # The single-cycle CPU shifter through address decode to cart_readdata
    # missed the 29.793 ns fast execution period by 30 ps at slow 0 C.
    set_clock_uncertainty -setup -add -from [get_clocks {gba_exec_fast}] -to [get_clocks {gba_exec_fast}] 0.950
}

set CRAM0_CLK_SYS_PERIOD_NS [get_clock_info -period $clk_sys_clock]
set CRAM0_LATCH_CYCLES 2
set CRAM0_ADDR_HOLD_CYCLES 1
set CRAM0_TAVS_NS 5.0
set CRAM0_TCVS_NS 7.0
set CRAM0_TAVH_NS 2.0

set CRAM0_ADDR_OUTPUT_MAX_NS [expr {$CRAM0_CLK_SYS_PERIOD_NS * $CRAM0_LATCH_CYCLES - $CRAM0_TAVS_NS}]
set CRAM0_CE_OUTPUT_MAX_NS [expr {$CRAM0_CLK_SYS_PERIOD_NS * $CRAM0_LATCH_CYCLES - $CRAM0_TCVS_NS}]
set CRAM0_ADV_OUTPUT_MAX_NS [expr {$CRAM0_CLK_SYS_PERIOD_NS * $CRAM0_ADDR_HOLD_CYCLES - $CRAM0_TAVH_NS}]
set CRAM0_OTHER_OUTPUT_MAX_NS $CRAM0_CE_OUTPUT_MAX_NS

set cram0_addr_output_ports [get_ports {cram0_a[*] cram0_dq[*]}]
set cram0_ce_output_ports [get_ports {cram0_ce0_n cram0_ce1_n}]
set cram0_adv_output_port [get_ports {cram0_adv_n}]
set cram0_other_output_ports [get_ports {cram0_clk cram0_cre cram0_lb_n cram0_oe_n cram0_ub_n cram0_we_n}]
set cram0_output_ports [get_ports {cram0_a[*] cram0_adv_n cram0_ce0_n cram0_ce1_n cram0_clk cram0_cre cram0_dq[*] cram0_lb_n cram0_oe_n cram0_ub_n cram0_we_n}]
set cram0_input_ports [get_ports {cram0_dq[*] cram0_wait}]

set_max_delay $CRAM0_ADDR_OUTPUT_MAX_NS -from $clk_sys_clock -to $cram0_addr_output_ports
set_max_delay $CRAM0_CE_OUTPUT_MAX_NS -from $clk_sys_clock -to $cram0_ce_output_ports
set_max_delay $CRAM0_ADV_OUTPUT_MAX_NS -from $clk_sys_clock -to $cram0_adv_output_port
set_max_delay $CRAM0_OTHER_OUTPUT_MAX_NS -from $clk_sys_clock -to $cram0_other_output_ports
set_min_delay 0.000 -from $clk_sys_clock -to $cram0_output_ports

# Read data is sampled by clk_sys after the controller's async access wait.
# Keep the FPGA-side input path bounded to one clk_sys cycle.
set_max_delay $CRAM0_CLK_SYS_PERIOD_NS -from $cram0_input_ports -to $clk_sys_clock
set_min_delay 0.000 -from $cram0_input_ports -to $clk_sys_clock

# Asynchronous Game Pak bus. There is no clock edge at the receiver.
# Bound clock-to-pad delay (including clock insertion) to two service
# periods. Even with zero delay on the following control edge this leaves
# 10 of the 12 guard cycles for setup/hold. SD rumble guards are longer.
# Read sample is one cycle before the end of a 28-cycle strobe. Allow one
# cycle for pad-to-register delay, leaving 28-1-2-1 = 24 cycles (~238 ns)
# for board, level shifters and cartridge response.
set gamepak_data [get_ports {cart_tran_bank1[*] cart_tran_bank2[*] cart_tran_bank3[*]}]
set gamepak_outputs [get_ports {cart_tran_bank* cart_tran_pin30 cart_tran_pin30_dir cart_pin30_pwroff_reset}]
set gamepak_period [get_clock_info -period $clk_sys_clock]
set gamepak_output_max [expr {2 * $gamepak_period}]
set_max_delay $gamepak_period -from $gamepak_data -to $clk_sys_clock
set_min_delay 0.000 -from $gamepak_data -to $clk_sys_clock
# The EverDrive sensor bridge samples the same pins on clk_74a, 36 cycles
# after /RD falls. One cycle for pad to register is ample.
set_max_delay [get_clock_info -period [get_clocks clk_74a]] -from $gamepak_data -to [get_clocks clk_74a]
set_min_delay 0.000 -from $gamepak_data -to [get_clocks clk_74a]
foreach driver [list $clk_sys_clock [get_clocks clk_74a]] {
    set_max_delay $gamepak_output_max -from $driver -to $gamepak_outputs
    set_min_delay 0.000 -from $driver -to $gamepak_outputs
}

# Non-SDRAM top-level I/O timing coverage:
# These APF/platform interfaces are not signed off with external setup/hold
# delays here. They are either protocol/wait-state timed, source-synchronous
# to fixed platform wiring, or handled by the APF bridge logic. Marking them
# false path keeps TimeQuest's "fully constrained" check focused on the paths
# this core actually constrains instead of reporting intentionally unmanaged
# board-level I/O.
set_false_path -from [get_ports { \
  bridge_1wire bridge_spimiso bridge_spimosi bridge_spiss \
  port_tran_sck port_tran_sd port_tran_si port_tran_so \
}]

set_false_path -to [get_ports { \
  bridge_1wire bridge_spimiso bridge_spimosi \
  port_tran_sck port_tran_sck_dir port_tran_sd port_tran_sd_dir \
  port_tran_si port_tran_si_dir port_tran_so port_tran_so_dir \
  scal_auddac scal_audlrck scal_audmclk scal_clk scal_de scal_hs scal_skip \
  scal_vid[*] scal_vs \
}]

# Multicycle path for SDRAM read capture:
# With ~248° phase (6831 ps), the sdram_clk edge is ~6.8 ns after sys_clk.
# The next sys_clk edge is only ~3.1 ns later (9934 - 6831 ps), which is
# less than tAC (5.5 ns) — data is NOT valid yet. It is captured on the
# 2nd sys_clk edge (~13 ns after sdram_clk). Multicycle setup of 2
# gives the fitter this relaxed timing window.
set_multicycle_path -setup -from [get_clocks {sdram_clk}] \
  -to [get_clocks {ic|mp1|mf_pllbase_inst|sys_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] 2
set_multicycle_path -hold -from [get_clocks {sdram_clk}] \
  -to [get_clocks {ic|mp1|mf_pllbase_inst|sys_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] 1

# Split-clock GBA cart cache:
# memorymux_extern updates its cache metadata only on clk6xIndex = 0. The
# clk6xIndex generator aligns that subphase away from the following clk1x
# capture edge, so cache_next has at least two 6x periods to settle before
# every execution consumer, including 2x: cache phase0 is the first service
# edge after launch, leaving two service periods before the next 2x edge.
# This includes cache-hit completion/control as well as
# cart_readdata; physical synthesis can absorb that control into CPU/DMA
# registers. Keep unrestricted 6x consumers at their normal timing.
# The ROM-cache regression checks both update phase and native-edge stability.
set_multicycle_path -setup -start 2 \
  -from [get_registers {*imemorymux_extern|cache_next*}] \
  -to   [get_clocks {gba_exec_native gba_exec_fast ic|mp1|mf_pllbase_inst|sys_pll_i|general[4].gpll~PLL_OUTPUT_COUNTER|divclk}]
set_multicycle_path -hold -start 1 \
  -from [get_registers {*imemorymux_extern|cache_next*}] \
  -to   [get_clocks {gba_exec_native gba_exec_fast ic|mp1|mf_pllbase_inst|sys_pll_i|general[4].gpll~PLL_OUTPUT_COUNTER|divclk}]

# Savestate internal registers now run at native clk1x. The old 100 MHz
# done_r/dout_r pipeline and its multicycle exceptions no longer apply.
# Check the native state bus at its ordinary single-cycle requirement.

# EWRAM native request capture: ewram_bridge samples this dedicated bank only
# on phase 2, the third 6x edge after the launching clk1x edge. CPU address
# calculation and byte rotation therefore have three 6x periods to settle.
# Scope the exception to that phase-enabled bank; backend logic and reset
# paths elsewhere retain their ordinary single-cycle checks.
set ewram_native_capture [get_registers { \
    *ewram_service|native_ena* *ewram_service|native_rnw* \
    *ewram_service|native_addr* *ewram_service|native_din* *ewram_service|native_be* \
}]
# The phase2 request bank still captures on the third service edge in both
# modes; at 2x this coincides with the next execution edge. Keep the matching
# hold adjustment, so the existing request must remain valid at capture.
set ewram_native_clock [get_clocks {gba_exec_native gba_exec_fast}]
set_multicycle_path -setup -end 3 -from $ewram_native_clock -to $ewram_native_capture
set_multicycle_path -hold -end 2 -from $ewram_native_clock -to $ewram_native_capture
