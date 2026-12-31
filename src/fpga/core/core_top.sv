//
// GBA core top-level for Analogue Pocket
//
// Wraps MiSTer gba_top.vhd with Pocket APF bridge, SDRAM, PSRAM,
// video adapter, audio I2S, and input mapping.
//

`default_nettype none

module core_top (

//
// physical connections
//

///////////////////////////////////////////////////
// clock inputs 74.25mhz. not phase aligned, so treat these domains as asynchronous

input   wire            clk_74a, // mainclk1
input   wire            clk_74b, // mainclk1

///////////////////////////////////////////////////
// cartridge interface
// switches between 3.3v and 5v mechanically
// output enable for multibit translators controlled by pic32

// GBA AD[15:8]
inout   wire    [7:0]   cart_tran_bank2,
output  wire            cart_tran_bank2_dir,

// GBA AD[7:0]
inout   wire    [7:0]   cart_tran_bank3,
output  wire            cart_tran_bank3_dir,

// GBA A[23:16]
inout   wire    [7:0]   cart_tran_bank1,
output  wire            cart_tran_bank1_dir,

// GBA [7] PHI#
// GBA [6] WR#
// GBA [5] RD#
// GBA [4] CS1#/CS#
//     [3:0] unwired
inout   wire    [7:4]   cart_tran_bank0,
output  wire            cart_tran_bank0_dir,

// GBA CS2#/RES#
inout   wire            cart_tran_pin30,
output  wire            cart_tran_pin30_dir,
output  wire            cart_pin30_pwroff_reset,

// GBA IRQ/DRQ
inout   wire            cart_tran_pin31,
output  wire            cart_tran_pin31_dir,

// infrared
input   wire            port_ir_rx,
output  wire            port_ir_tx,
output  wire            port_ir_rx_disable,

// GBA link port
inout   wire            port_tran_si,
output  wire            port_tran_si_dir,
inout   wire            port_tran_so,
output  wire            port_tran_so_dir,
inout   wire            port_tran_sck,
output  wire            port_tran_sck_dir,
inout   wire            port_tran_sd,
output  wire            port_tran_sd_dir,

///////////////////////////////////////////////////
// cellular psram 0 and 1, two chips (64mbit x2 dual die per chip)

output  wire    [21:16] cram0_a,
inout   wire    [15:0]  cram0_dq,
input   wire            cram0_wait,
output  wire            cram0_clk,
output  wire            cram0_adv_n,
output  wire            cram0_cre,
output  wire            cram0_ce0_n,
output  wire            cram0_ce1_n,
output  wire            cram0_oe_n,
output  wire            cram0_we_n,
output  wire            cram0_ub_n,
output  wire            cram0_lb_n,

output  wire    [21:16] cram1_a,
inout   wire    [15:0]  cram1_dq,
input   wire            cram1_wait,
output  wire            cram1_clk,
output  wire            cram1_adv_n,
output  wire            cram1_cre,
output  wire            cram1_ce0_n,
output  wire            cram1_ce1_n,
output  wire            cram1_oe_n,
output  wire            cram1_we_n,
output  wire            cram1_ub_n,
output  wire            cram1_lb_n,

///////////////////////////////////////////////////
// sdram, 512mbit 16bit

output  wire    [12:0]  dram_a,
output  wire    [1:0]   dram_ba,
inout   wire    [15:0]  dram_dq,
output  wire    [1:0]   dram_dqm,
output  wire            dram_clk,
output  wire            dram_cke,
output  wire            dram_ras_n,
output  wire            dram_cas_n,
output  wire            dram_we_n,

///////////////////////////////////////////////////
// sram, 1mbit 16bit

output  wire    [16:0]  sram_a,
inout   wire    [15:0]  sram_dq,
output  wire            sram_oe_n,
output  wire            sram_we_n,
output  wire            sram_ub_n,
output  wire            sram_lb_n,

///////////////////////////////////////////////////
// vblank driven by dock for sync in a certain mode

input   wire            vblank,

///////////////////////////////////////////////////
// i/o to 6515D breakout usb uart

output  wire            dbg_tx,
input   wire            dbg_rx,

///////////////////////////////////////////////////
// i/o pads near jtag connector user can solder to

output  wire            user1,
input   wire            user2,

///////////////////////////////////////////////////
// RFU internal i2c bus

inout   wire            aux_sda,
output  wire            aux_scl,

///////////////////////////////////////////////////
// RFU, do not use
output  wire            vpll_feed,


//
// logical connections
//

///////////////////////////////////////////////////
// video, audio output to scaler
output  wire    [23:0]  video_rgb,
output  wire            video_rgb_clock,
output  wire            video_rgb_clock_90,
output  wire            video_de,
output  wire            video_skip,
output  wire            video_vs,
output  wire            video_hs,

output  wire            audio_mclk,
input   wire            audio_adc,
output  wire            audio_dac,
output  wire            audio_lrck,

///////////////////////////////////////////////////
// bridge bus connection
// synchronous to clk_74a
output  wire            bridge_endian_little,
input   wire    [31:0]  bridge_addr,
input   wire            bridge_rd,
output  reg     [31:0]  bridge_rd_data,
input   wire            bridge_wr,
input   wire    [31:0]  bridge_wr_data,

///////////////////////////////////////////////////
// controller data
//
// key bitmap:
//   [0]    dpad_up
//   [1]    dpad_down
//   [2]    dpad_left
//   [3]    dpad_right
//   [4]    face_a
//   [5]    face_b
//   [6]    face_x
//   [7]    face_y
//   [8]    trig_l1
//   [9]    trig_r1
//   [10]   trig_l2
//   [11]   trig_r2
//   [12]   trig_l3
//   [13]   trig_r3
//   [14]   face_select
//   [15]   face_start
//   [31:28] type
// joy values - unsigned
//   [ 7: 0] lstick_x
//   [15: 8] lstick_y
//   [23:16] rstick_x
//   [31:24] rstick_y
// trigger values - unsigned
//   [ 7: 0] ltrig
//   [15: 8] rtrig
//
input   wire    [31:0]  cont1_key,
input   wire    [31:0]  cont2_key,
input   wire    [31:0]  cont3_key,
input   wire    [31:0]  cont4_key,
input   wire    [31:0]  cont1_joy,
input   wire    [31:0]  cont2_joy,
input   wire    [31:0]  cont3_joy,
input   wire    [31:0]  cont4_joy,
input   wire    [15:0]  cont1_trig,
input   wire    [15:0]  cont2_trig,
input   wire    [15:0]  cont3_trig,
input   wire    [15:0]  cont4_trig

);

// not using the IR port, so turn off both the LED, and
// disable the receive circuit to save power
assign port_ir_tx = 0;
assign port_ir_rx_disable = 1;

// bridge endianness
assign bridge_endian_little = 0;

// ---- Rumble driver (cart slot: DS Rumble Pak or GPIO rumble cart) ----
wire cart_selected, cart_powered;
// EverDrive sensor bridge: wants the slot / owns the slot (see below)
wire edb_want, edb_own;
// Pin map:
//   bank3[7:0] = AD[7:0]
//   bank2[7:0] = AD[15:8]
//   bank1[7:0] = A[23:16]
//   bank0[4]   = /CS
//   bank0[5]   = /RD
//   bank0[6]   = /WR
//   bank0[7]   = PHI
//   pin30      = /CS2 (SRAM select)
// One driver serves both device types without detection, using real GBA
// ROM-bus write cycles (address latched on /CS fall, data on /WR rise):
//   DS Rumble Pak: tick actuator. It latches AD1 on /WR rise and ignores
//     /CS and address. It moves on each AD1 change, so AD1 flips once per
//     2.54 ms while rumble is on (timing from budude2 GBC, rescaled to clk_74a).
//   GPIO rumble cart (Drill Dozer, WarioWare Twisted): motor on GPIO3 level.
//     Write 80000C6h (direction) = bit3 out, then 80000C4h (data) = bit3 motor.
// Each update writes direction then data. Both carry AD1 = the current tick
// state, so the DS pak sees one AD1 change per update at most. An update runs
// whenever the tick or motor level changes, and again every ~14 ms so a cart
// inserted later is set up. A[23:16] = 0, so writes stay in the 80000xxh ROM
// window (never EEPROM, which sits at A23+).

wire cart_rumble;                    // from gba_top, clk_sys domain
wire cart_rumble_74;                 // synced to clk_74a
synch_3 cart_rumble_sync(cart_rumble, cart_rumble_74, clk_74a);

localparam [17:0] RUMBLE_PERIOD   = 18'd188560;  // 2.540 ms per flip

// AD1 flips once per period while cart_rumble is high (toggle, not gate),
// so any game "on" pulse, however short, produces at least one flip and
// game software-PWM (Drill Dozer GPIO3) can't alias against a fixed
// carrier. When idle, flips stop and AD1 holds its last value.
reg [17:0] rumble_cnt = 18'd0;       // 0 = idle
reg        rumble_ad1 = 1'b0;

always @(posedge clk_74a) begin
    if (rumble_cnt == 18'd0 || rumble_cnt == RUMBLE_PERIOD - 18'd1) begin
        if (cart_rumble_74) begin
            rumble_ad1 <= ~rumble_ad1;
            rumble_cnt <= 18'd1;
        end else begin
            rumble_cnt <= 18'd0;
        end
    end else begin
        rumble_cnt <= rumble_cnt + 18'd1;
    end
end

// Bus write sequencer. One write = 120 clk (~1.6 us) in 20-clk (~270 ns) phases:
//   0-19 address setup, 20-39 /CS low (address latched), 40-59 data setup,
//   60-79 /WR low, 80-99 /WR high (data latched), 100-119 /CS high.
localparam [15:0] GPIO_DATA_ADDR = 16'h0062;  // 80000C4h / 2
localparam [15:0] GPIO_DIR_ADDR  = 16'h0063;  // 80000C6h / 2

reg [19:0] rumble_refresh = 20'd0;   // 2^20 clk = 14.1 ms
reg        refresh_due    = 1'b1;    // set up the cart once after config
reg        wr_busy        = 1'b0;
wire rumble_enabled = (reset_n || wr_busy) && !cart_selected && cart_powered && !edb_own;
reg        wr_data_phase  = 1'b0;    // 0 = direction write, 1 = data write
reg [6:0]  wr_cnt         = 7'd0;
reg        sent_motor     = 1'b0;
reg        sent_ad1       = 1'b0;

reg [15:0] rumble_ad      = 16'h0000;
reg        rumble_cs_n    = 1'b1;
reg        rumble_wr_n    = 1'b1;

wire [15:0] wr_addr = wr_data_phase ? GPIO_DATA_ADDR : GPIO_DIR_ADDR;
wire [15:0] wr_data = wr_data_phase ? {12'h000, sent_motor, 1'b0, sent_ad1, 1'b0}
                                    : {12'h000, 1'b1,       1'b0, sent_ad1, 1'b0};

always @(posedge clk_74a) begin
    rumble_refresh <= rumble_refresh + 20'd1;
    if (&rumble_refresh) refresh_due <= 1'b1;

    if (!rumble_enabled) begin
        wr_busy <= 0;
        refresh_due <= 1;
    end else if (!wr_busy) begin
        if (!edb_want && (refresh_due || sent_ad1 != rumble_ad1 || sent_motor != cart_rumble_74)) begin
            refresh_due   <= 1'b0;
            sent_ad1      <= rumble_ad1;
            sent_motor    <= cart_rumble_74;
            wr_busy       <= 1'b1;
            wr_data_phase <= 1'b0;
            wr_cnt        <= 7'd0;
        end
    end else if (wr_cnt == 7'd119) begin
        wr_cnt <= 7'd0;
        if (wr_data_phase || !reset_n) wr_busy <= 1'b0;
        wr_data_phase <= ~wr_data_phase;
    end else begin
        wr_cnt <= wr_cnt + 7'd1;
    end

    // Registered pin outputs. Between writes AD keeps the last data value.
    if (wr_busy) begin
        rumble_ad   <= (wr_cnt < 7'd40) ? wr_addr : wr_data;
        rumble_cs_n <= ~(wr_cnt >= 7'd20 && wr_cnt < 7'd100);
        rumble_wr_n <= ~(wr_cnt >= 7'd60 && wr_cnt < 7'd80);
    end else begin
        rumble_cs_n <= 1'b1;
        rumble_wr_n <= 1'b1;
    end
end

// APF selects the owner while held in reset. Keep strobes inactive until
// power is available. A rejected Play Cartridge never falls back to rumble.
wire reset_n_sys;
synch_3 s_reset_sys(.i(reset_n), .o(reset_n_sys), .clk(clk_sys));
wire slot_requested, slot_loaded;
synch_3 slot_enable_sync(.i(reset_n && cart_selected && cart_powered), .o(slot_requested), .clk(clk_sys));
wire [15:0] slot_ad;
wire [7:0] slot_high;
wire slot_ad_oe, slot_high_oe, slot_cs_n, slot_cs2_n, slot_rd_n, slot_wr_n;
// Reset Enter stops new requests. Keep ownership through the strobe and
// data hold of a live transaction even if the guest has already stopped.
wire slot_enabled = slot_requested || (slot_loaded && (slot_ad_oe || slot_high_oe));
// The EverDrive sensor bridge (edgba_bridge.sv) takes the slot from the
// rumble driver while an SD tilt/gyro game runs. It never runs in Play
// Cartridge mode, where the sequencer already reaches a real sensor cart.
wire [15:0] edb_ad_out;
wire [7:0]  edb_ahi_out;
wire        edb_ad_oe, edb_ahi_oe;
wire        edb_cs_n, edb_rd_n, edb_wr_n, edb_cs2_n, edb_phi;
wire [15:0] pin_ad = edb_own ? edb_ad_out : rumble_enabled ? rumble_ad : slot_ad;
wire [7:0] pin_high = edb_own ? edb_ahi_out : rumble_enabled ? 8'h00 : slot_high;
wire pin_ad_oe = edb_own ? edb_ad_oe : rumble_enabled || (slot_enabled && slot_ad_oe);
wire pin_high_oe = edb_own ? edb_ahi_oe : rumble_enabled || (slot_enabled && slot_high_oe);
assign cart_tran_bank3     = pin_ad_oe ? pin_ad[7:0] : 8'hzz;
assign cart_tran_bank3_dir = pin_ad_oe;
assign cart_tran_bank2     = pin_ad_oe ? pin_ad[15:8] : 8'hzz;
assign cart_tran_bank2_dir = pin_ad_oe;
assign cart_tran_bank1     = pin_high_oe ? pin_high : 8'hzz;
assign cart_tran_bank1_dir = pin_high_oe;
assign cart_tran_bank0     = edb_own ? {edb_phi, edb_wr_n, edb_rd_n, edb_cs_n} :
                             rumble_enabled ? {1'b0, rumble_wr_n, 1'b1, rumble_cs_n} :
                             slot_enabled ? {1'b0, slot_wr_n, slot_rd_n, slot_cs_n} : 4'hf;
assign cart_tran_bank0_dir = 1'b1;
assign cart_tran_pin30 = edb_own ? edb_cs2_n : slot_enabled && slot_cs2_n;
assign cart_tran_pin30_dir = (slot_enabled || edb_own) ? 1'b1 : 1'bz;
assign cart_pin30_pwroff_reset = slot_enabled || edb_own;
assign cart_tran_pin31 = 1'bz;
assign cart_tran_pin31_dir = 1'b0;

// ---- Link Cable ----
// The sensor build leaves it out: Yoshi and WarioWare have no link support,
// Koro Koro only loses multiplayer.
`ifdef GBA_SENSOR
localparam logic GBA_LINK_ENABLE = 1'b0;
localparam logic GBA_SENSOR_BUILD = 1'b1;
`else
localparam logic GBA_LINK_ENABLE = 1'b1;
localparam logic GBA_SENSOR_BUILD = 1'b0;
`endif
// gba_serial owns the mode mux and supplies one value/OE pair per physical
// pin. Keep the FPGA pad and Pocket level-translator direction in lockstep.
// Feeding every pad back also permits GPIO readback and driven-pin feedback.
wire serial_so_out;
wire serial_so_oe;
wire serial_so_in = port_tran_so;
wire serial_si_out;
wire serial_si_oe;
wire serial_si_in = port_tran_si;
wire serial_sd_out;
wire serial_sd_oe;
wire serial_sd_in = port_tran_sd;
wire serial_sc_out;
wire serial_sc_oe;
wire serial_sc_in = port_tran_sck;
wire serial_link_active;

assign port_tran_so     = serial_so_oe ? serial_so_out : 1'bz;
assign port_tran_so_dir = serial_so_oe;

assign port_tran_si     = serial_si_oe ? serial_si_out : 1'bz;
assign port_tran_si_dir = serial_si_oe;

assign port_tran_sd     = serial_sd_oe ? serial_sd_out : 1'bz;
assign port_tran_sd_dir = serial_sd_oe;

assign port_tran_sck     = serial_sc_oe ? serial_sc_out : 1'bz;
assign port_tran_sck_dir = serial_sc_oe;

// ---- PSRAM Controller (save import staging) ----
// Die 1 stages packed APF save words. Runtime reads, writes and exports use
// SDRAM, which is also initialized directly when no save is supplied.
wire        psram_busy;
wire        psram_read_avail;
wire [15:0] psram_data_out;
wire        psram_write_en;
wire        psram_read_en;
wire [15:0] psram_word_addr;
wire [15:0] save_write_data;

psram #(
    .CLOCK_SPEED ( 100.66 )       // clk_sys ≈ 100.663296 MHz
) psram_cram0 (
    .clk            ( clk_sys ),

    .bank_sel       ( 1'b1 ),
    .addr           ( {6'd0, psram_word_addr} ),

    .write_en       ( psram_write_en ),
    .data_in        ( save_write_data ),
    .write_high_byte( 1'b1 ),
    .write_low_byte ( 1'b1 ),

    .read_en        ( psram_read_en ),
    .read_avail     ( psram_read_avail ),
    .data_out       ( psram_data_out ),

    .busy           ( psram_busy ),

    // Physical cram0 pins
    .cram_a         ( cram0_a ),
    .cram_dq        ( cram0_dq ),
    .cram_wait      ( cram0_wait ),
    .cram_clk       ( cram0_clk ),
    .cram_adv_n     ( cram0_adv_n ),
    .cram_cre       ( cram0_cre ),
    .cram_ce0_n     ( cram0_ce0_n ),
    .cram_ce1_n     ( cram0_ce1_n ),
    .cram_oe_n      ( cram0_oe_n ),
    .cram_we_n      ( cram0_we_n ),
    .cram_ub_n      ( cram0_ub_n ),
    .cram_lb_n      ( cram0_lb_n )
);

assign cram1_a = 'h0;
assign cram1_dq = {16{1'bZ}};
assign cram1_clk = 0;
assign cram1_adv_n = 1;
assign cram1_cre = 0;
assign cram1_ce0_n = 1;
assign cram1_ce1_n = 1;
assign cram1_oe_n = 1;
assign cram1_we_n = 1;
assign cram1_ub_n = 1;
assign cram1_lb_n = 1;

wire new_dataslot_load_start;

// ---- Shared APF ingress ----
// A write is retired only when its destination accepts it. The completion
// fence also covers the final pending SDRAM word, PSRAM and native BIOS port.
localparam [1:0] INGRESS_ROM  = 2'd1;
localparam [1:0] INGRESS_SAVE = 2'd2;
localparam [1:0] INGRESS_BIOS = 2'd3;

wire        ingress_valid;
wire [1:0]  ingress_dest;
wire [27:0] ingress_addr;
wire [15:0] ingress_data;
wire        ingress_ready;
wire        ingress_fence_ready;
wire        ingress_fence_done;

apf_write_ingress write_ingress (
    .clk_74a              ( clk_74a ),
    .clk_memory           ( clk_sys ),
    .bridge_wr            ( bridge_wr ),
    .bridge_endian_little ( bridge_endian_little ),
    .bridge_addr          ( bridge_addr ),
    .bridge_wr_data       ( bridge_wr_data ),
    .completion_request   ( dataslot_allcomplete ),
    .write_valid          ( ingress_valid ),
    .write_dest           ( ingress_dest ),
    .write_addr           ( ingress_addr ),
    .write_data           ( ingress_data ),
    .write_ready          ( ingress_ready ),
    .fence_valid          (),
    .fence_ready          ( ingress_fence_ready ),
    .fence_done           ( ingress_fence_done ),
    .write_busy           ()
);

wire ingress_accept = ingress_valid && ingress_ready;
wire cart_mode;
synch_3 cart_mode_sync(.i(cart_selected), .o(cart_mode), .clk(clk_sys));
wire save_loader_wr = ingress_accept && ingress_dest == INGRESS_SAVE && !cart_mode;
wire [27:0] save_loader_addr = ingress_addr;
wire [15:0] save_loader_data = ingress_data;

wire bios_ingress_busy;
wire save_loader_ready;
wire save_writes_idle;
wire sdram_ready, sdram_wr_pending, ss_write_reserve, save_init_wr_req;
wire boot_wr_blocked = sdram_wr_pending || ss_write_reserve;
assign ingress_ready = ingress_dest == INGRESS_BIOS ? !bios_ingress_busy :
                       ingress_dest == INGRESS_SAVE ? save_loader_ready :
                       cart_mode || (sdram_ready && !boot_wr_blocked && !save_init_wr_req);
assign ingress_fence_ready = save_writes_idle && !bios_ingress_busy &&
                             sdram_ready && !sdram_wr_pending;

reg loader_drained;
always @(posedge clk_sys) begin
    if (~pll_core_locked || new_dataslot_load_start)
        loader_drained <= 1'b0;
    else if (ingress_fence_done)
        loader_drained <= 1'b1;
end

// Write interface for both boot sources. Share the SDRAM offset, length and quirk detector.
// Leave APF's Ready To Run handshake independent of the post-power copy.
wire slot_rom_wr, slot_invalid;
wire [7:0] slot_progress;
wire [23:0] slot_index;
wire [15:0] slot_rom_data;
wire slot_req, slot_rnw, slot_32, slot_dma3, slot_done;
wire [27:0] slot_addr;
wire [7:0] slot_wdata;
wire [31:0] slot_rdata;
// Play Cartridge routes save and GPIO cycles to the slot from the first
// guest instruction. The sequencer waits for the ROM copy and guest reset.
wire slot_live;
synch_3 slot_live_sync(.i(cart_mode), .o(slot_live), .clk(clk_gba_exec));

gamepak physical_cart (
    .clk(clk_sys), .enable(slot_enabled && loader_drained && sdram_ready),
    .guest_reset(reset_gba || !slot_requested), .wr_pending(boot_wr_blocked),
    .rom_wr(slot_rom_wr), .rom_index(slot_index), .rom_data(slot_rom_data), .loaded(slot_loaded),
    .invalid(slot_invalid), .progress(slot_progress),
    .req(slot_req), .addr(slot_addr), .rnw(slot_rnw), .word_access(slot_32),
    .wdata(slot_wdata), .dma3(slot_dma3), .done(slot_done), .rdata(slot_rdata),
    .ad_in({cart_tran_bank2, cart_tran_bank3}), .high_in(cart_tran_bank1),
    .ad_out(slot_ad), .high_out(slot_high), .ad_oe(slot_ad_oe), .high_oe(slot_high_oe),
    .cs_n(slot_cs_n), .cs2_n(slot_cs2_n), .rd_n(slot_rd_n), .wr_n(slot_wr_n)
);
wire rom_loader_wr = cart_mode ? slot_rom_wr : ingress_accept && ingress_dest == INGRESS_ROM;
wire [27:0] rom_loader_addr = cart_mode ? {3'b0, slot_index, 1'b0} : ingress_addr;
wire [15:0] rom_loader_data = cart_mode ? slot_rom_data : ingress_data;

// ---- BIOS loading ----
wire        bios_32_wr;
wire [11:0] bios_32_addr;
wire [31:0] bios_32_data;

bios_loader bios_import (
    .clk_sys                 ( clk_sys ),
    .clk_gba_1x              ( clk_gba_exec ),
    .ingress_accept          ( ingress_accept && ingress_dest == INGRESS_BIOS ),
    .ingress_addr            ( ingress_addr ),
    .ingress_data            ( ingress_data ),
    .bios_ingress_busy       ( bios_ingress_busy ),
    .bios_32_wr              ( bios_32_wr ),
    .bios_32_addr            ( bios_32_addr ),
    .bios_32_data            ( bios_32_data )
);

// ---- SD save import ----
wire        det_flash_1m;
// Save size in clk_sys domain (cart save only, excludes RTC bytes)
// sram_quirk games may still use EEPROM for saves (e.g. Dragon Ball Z titles),
// so use the default 64 KB to ensure EEPROM data is persisted.
// Preserve a complete second bank even when a modified ROM lacks the
// FLASH1M signature. File length alone must not change the chip ID a game sees.
wire full_save_loaded;
wire save_128k = det_flash_1m || full_save_loaded;
wire [23:0] save_size_sys = save_128k ? 24'h02_0000 : 24'h01_0000;

wire [24:0]  save_init_wr_addr;
wire [15:0]  save_init_wr_data;
wire         save_data_received;
wire         save_sdram_init_done;
wire [15:0]  save_boot_cache_valid;
wire [127:0] save_boot_cache_data;

save_import save_importer (
    .clk_sys                 ( clk_sys ),
    .pll_core_locked         ( pll_core_locked ),
    .new_dataslot_load_start ( new_dataslot_load_start ),
    .loader_drained          ( loader_drained && !cart_mode ),
    .save_loader_wr          ( save_loader_wr ),
    .save_loader_addr        ( save_loader_addr ),
    .save_loader_data        ( save_loader_data ),
    .save_size_sys           ( save_size_sys ),
    .loader_ready            ( save_loader_ready ),
    .writes_idle             ( save_writes_idle ),
    .psram_busy              ( psram_busy ),
    .psram_read_avail        ( psram_read_avail ),
    .psram_data_out          ( psram_data_out ),
    .psram_write_en          ( psram_write_en ),
    .psram_read_en           ( psram_read_en ),
    .psram_word_addr         ( psram_word_addr ),
    .save_write_data         ( save_write_data ),
    .rom_loader_wr           ( rom_loader_wr ),
    .sdram_wr_pending        ( boot_wr_blocked ),
    .save_init_wr_req        ( save_init_wr_req ),
    .save_init_wr_addr       ( save_init_wr_addr ),
    .save_init_wr_data       ( save_init_wr_data ),
    .save_data_received      ( save_data_received ),
    .full_save_loaded        ( full_save_loaded ),
    .save_sdram_init_done    ( save_sdram_init_done ),
    .save_boot_cache_valid   ( save_boot_cache_valid ),
    .save_boot_cache_data    ( save_boot_cache_data )
);

// ---- SD save and RTC export ----
wire [31:0] save_read_bridge_data;
reg slot_load_complete = 1'b0;
wire save_ready_74a, rtc_ready_74a;
synch_3 s_save_ready(.i(save_sdram_init_done), .o(save_ready_74a), .clk(clk_74a));
wire slot10_read_ready = slot_load_complete && save_ready_74a;
wire slot11_read_ready = slot_load_complete && rtc_ready_74a;
// Block stale data even if the host reads the slot after a rejection.
wire save_read_allowed = !cart_selected &&
                         (bridge_addr[27:24] != 4'h0 || slot10_read_ready) &&
                         (bridge_addr[27:24] != 4'h1 || slot11_read_ready);
wire        save_unloader_rd;
wire [27:0] save_unloader_addr;
wire [15:0] save_unloader_data;
wire        save_unloader_ready;

data_unloader #(
    .ADDRESS_MASK_UPPER_4   ( 4'h2 ),
    .ADDRESS_SIZE           ( 28 ),
    .READ_MEM_CLOCK_DELAY   ( 1 ),          // Completion comes from save_unloader_ready
    .INPUT_WORD_SIZE        ( 2 )           // 16-bit input
) save_data_unloader (
    .clk_74a            ( clk_74a ),
    .clk_memory         ( clk_sys ),

    .bridge_rd          ( bridge_rd && save_read_allowed ),
    .bridge_endian_little ( bridge_endian_little ),
    .bridge_addr        ( bridge_addr ),
    .bridge_rd_data     ( save_read_bridge_data ),

    .read_en            ( save_unloader_rd ),
    .read_addr          ( save_unloader_addr ),
    .read_data          ( save_unloader_data ),
    .read_ready         ( save_unloader_ready )
);

wire [31:0] sdram_rd_data;
wire        save_export_rd_req;
wire [24:0] save_export_rd_addr;
wire        save_export_rd_ready;
wire        save_export_active;
wire        rtc_read;
wire [15:0] rtc_unload_word;

save_export save_exporter (
    .clk_sys                 ( clk_sys ),
    .pll_core_locked         ( pll_core_locked ),
    .save_size_sys           ( save_size_sys ),
    .save_unloader_rd        ( save_unloader_rd ),
    .save_unloader_addr      ( save_unloader_addr ),
    .save_unloader_data      ( save_unloader_data ),
    .save_unloader_ready     ( save_unloader_ready ),
    .save_export_active      ( save_export_active ),
    .rtc_read                ( rtc_read ),
    .rtc_unload_word         ( rtc_unload_word ),
    .save_export_rd_req      ( save_export_rd_req ),
    .save_export_rd_addr     ( save_export_rd_addr ),
    .save_export_rd_ready    ( save_export_rd_ready ),
    .sdram_rd_byte           ( sdram_rd_data[7:0] )
);

// ---- EWRAM service on the phase-related 6x clock ----
// MiSTer accuracy's native wait-state schedule remains in gba_memorymux.
// Cache/FIFO/SDRAM handling runs at 6x and holds completion for that consumer.
wire ewram_ena_1x, ewram_rnw_1x, ewram_done_1x;
wire [15:0] ewram_addr_1x;
wire [31:0] ewram_din_1x, ewram_dout_1x;
wire [3:0] ewram_be_1x;
wire sdram_ch2_rd, sdram_ch2_wr, sdram_ch2_ready;
wire [24:0] sdram_ch2_addr;
wire [31:0] sdram_ch2_din, sdram_ch2_dout;
wire ewram_read_urgent, ewram_idle, ff_ewram_idle;
wire reset_gba;
// The execution clock passes through the global selector. Keep its reset
// crossing local. Only the service register fans out into the backend.
reg ewram_reset_sys = 1'b1;
always @(posedge clk_sys) ewram_reset_sys <= reset_gba;
wire ff_select, ff_phase_mask, ff_pause, ff_fill_inhibit, ff_wall_tick;
wire ff_parked, ff_cart_idle, ff_paused, ff_reset_hold, ff_save, ff_load;
wire [7:0] ff_elapsed;

ewram_bridge ewram_service (
    .clk(clk_sys), .clk1x(clk_gba_exec), .locked(pll_core_locked), .reset(ewram_reset_sys),
    .ff_select(ff_select), .ff_phase_mask(ff_phase_mask),
    .ena(ewram_ena_1x), .rnw(ewram_rnw_1x), .address(ewram_addr_1x),
    .din(ewram_din_1x), .be(ewram_be_1x), .dout(ewram_dout_1x), .done(ewram_done_1x),
    .sdram_rd(sdram_ch2_rd), .sdram_wr(sdram_ch2_wr), .sdram_addr(sdram_ch2_addr),
    .sdram_din(sdram_ch2_din), .sdram_dout(sdram_ch2_dout), .sdram_ready(sdram_ch2_ready),
    .timeout_error(), .read_urgent(ewram_read_urgent), .idle(ewram_idle), .ff_idle(ff_ewram_idle)
);

// ---- SDRAM Controller (runtime ROM, saves, EWRAM, and staging) ----
// Runtime ROM and emulated SD saves use memorymux_extern's cart service channel.
// EWRAM uses ch2 through the split-clock bridge.
// Ch1 is used for boot-time ROM writes, save import/clear writes, save export
// reads, and save-state staging.
wire        sdram_rd_ready;
wire [31:0] sdram_rd_data_second;

// Runtime cart ROM and cart-save service channel from gba_pocket_split/memorymux_extern
wire [31:0] gba_cart_sdram_din;
wire [31:0] gba_cart_sdram_dout;
wire [26:0] gba_cart_sdram_addr;
wire        gba_cart_sdram_rnw;
wire        gba_cart_sdram_ena;
wire        gba_cart_sdram_cancel;
wire        gba_cart_sdram_refresh;
wire        gba_cart_sdram_done16;
wire        gba_cart_sdram_done32;

// Save state staging SDRAM signals
wire        ss_sdram_wr_req;
wire [24:0] ss_sdram_wr_addr;
wire [15:0] ss_sdram_wr_data;
wire        ss_sdram_rd_req;
wire [24:0] ss_sdram_rd_addr;
wire        ss_sdram_rd_ready;

wire        sdram_wr_req_mux;
wire [24:0] sdram_wr_addr_mux;
wire [15:0] sdram_wr_data_mux;
wire        sdram_rd_req_mux;
wire [24:0] sdram_rd_addr_mux;

// Channel 1 writes use 16-bit word addresses, reads use 32-bit word addresses.
localparam [24:0] GBA_ROM_SDRAM_WORD_OFFSET = 25'd262144; // 0x80000 bytes / 2
wire [24:0] rom_word_addr = rom_loader_addr[25:1] + GBA_ROM_SDRAM_WORD_OFFSET;

sdram_ch1_arbiter ch1_arbiter (
    .clk_sys                 ( clk_sys ),
    .pll_core_locked         ( pll_core_locked ),
    .rom_loader_wr           ( rom_loader_wr ),
    .rom_word_addr           ( rom_word_addr ),
    .rom_loader_data         ( rom_loader_data ),
    .save_init_wr_req        ( save_init_wr_req ),
    .save_init_wr_addr       ( save_init_wr_addr ),
    .save_init_wr_data       ( save_init_wr_data ),
    .ss_sdram_wr_req         ( ss_sdram_wr_req ),
    .ss_sdram_wr_addr        ( ss_sdram_wr_addr ),
    .ss_sdram_wr_data        ( ss_sdram_wr_data ),
    .sdram_wr_req_mux        ( sdram_wr_req_mux ),
    .sdram_wr_addr_mux       ( sdram_wr_addr_mux ),
    .sdram_wr_data_mux       ( sdram_wr_data_mux ),
    .save_export_rd_req      ( save_export_rd_req ),
    .save_export_rd_addr     ( save_export_rd_addr ),
    .save_export_rd_ready    ( save_export_rd_ready ),
    .ss_sdram_rd_req         ( ss_sdram_rd_req ),
    .ss_sdram_rd_addr        ( ss_sdram_rd_addr ),
    .ss_sdram_rd_ready       ( ss_sdram_rd_ready ),
    .sdram_rd_req_mux        ( sdram_rd_req_mux ),
    .sdram_rd_addr_mux       ( sdram_rd_addr_mux ),
    .sdram_rd_ready          ( sdram_rd_ready )
);

sdram_pocket sdram (
    .clk            ( clk_sys ),
    .clk_sdram      ( clk_sys_90 ),
    .reset          ( ~pll_core_locked ),

    // Ch1 reads serve save export and state restore.
    .rd_req         ( sdram_rd_req_mux ),
    .rd_addr        ( sdram_rd_addr_mux ),
    .rd_data        ( sdram_rd_data ),
    .rd_data_second ( sdram_rd_data_second ),
    .rd_ready       ( sdram_rd_ready ),

    // Ch1 writes serve ROM loading, save initialization and state staging.
    .wr_req         ( sdram_wr_req_mux ),
    .wr_addr        ( sdram_wr_addr_mux ),
    .wr_data        ( sdram_wr_data_mux ),

    // Ch2 receives full words from the EWRAM bridge.
    .ch2_rd         ( sdram_ch2_rd ),
    .ch2_urgent     ( ewram_read_urgent ),
    .ch2_wr         ( sdram_ch2_wr ),
    .ch2_addr       ( sdram_ch2_addr ),
    .ch2_din        ( sdram_ch2_din ),
    .ch2_dout       ( sdram_ch2_dout ),
    .ch2_ready      ( sdram_ch2_ready ),

    // Runtime cart/save service — from memorymux_extern in the 6x domain
    .cart_addr      ( gba_cart_sdram_addr ),
    .cart_din       ( gba_cart_sdram_din ),
    .cart_dout      ( gba_cart_sdram_dout ),
    .cart_req       ( gba_cart_sdram_ena ),
    .cart_cancel    ( gba_cart_sdram_cancel ),
    .cart_rnw       ( gba_cart_sdram_rnw ),
    .cart_ready     ( gba_cart_sdram_done32 ),
    .cart_ready16   ( gba_cart_sdram_done16 ),
    .cart_refresh   ( save_export_active ? 1'b0 : gba_cart_sdram_refresh ),

    .sdram_ready    ( sdram_ready ),
    .wr_pending     ( sdram_wr_pending ),

    // Physical SDRAM pins
    .dram_a         ( dram_a ),
    .dram_ba        ( dram_ba ),
    .dram_dq        ( dram_dq ),
    .dram_dqm       ( dram_dqm ),
    .dram_clk       ( dram_clk ),
    .dram_cke       ( dram_cke ),
    .dram_ras_n     ( dram_ras_n ),
    .dram_cas_n     ( dram_cas_n ),
    .dram_we_n      ( dram_we_n )
);

// Track ROM size — capture last byte address written during loading.
// MiSTer captures ioctl_addr at falling edge of cart_download; ioctl_addr
// is incremented after each write, so it points past the last byte.
// We emulate this: (last_byte_addr + 2) >> 2 gives past-the-end DWORD index.
reg [24:0] last_rom_halfword;
always @(posedge clk_sys) begin
    if (~pll_core_locked || new_dataslot_load_start)
        last_rom_halfword <= 0;
    else if (rom_loader_wr)
        last_rom_halfword <= rom_loader_addr[25:1];
end
wire [24:0] max_rom_addr = {1'b0, last_rom_halfword[24:1]} + last_rom_halfword[0];

// ---- Save Type Detection (MiSTer shift register during ROM download) ----
// Watches rom_loader_wr/data/addr during boot — no SDRAM reads needed.
// In cartridge mode this stream runs after dataslot_allcomplete.
wire [31:0] detected_cart_id;
wire        det_cart_id_valid;

save_type_detector save_det (
    .clk             ( clk_sys ),
    .reset           ( ~pll_core_locked || new_dataslot_load_start ),

    // ROM download stream from the shared ingress
    .rom_wr          ( rom_loader_wr ),
    .rom_data        ( rom_loader_data ),
    .rom_addr        ( rom_loader_addr ),

    // Results
    .flash_1m        ( det_flash_1m ),
    .cart_id         ( detected_cart_id ),
    .cart_id_valid   ( det_cart_id_valid )
);

// ---- Cart Quirk Database ----
// After save_type_detector captures cart_id, look up game-specific quirks.
wire        quirk_sram;
wire        quirk_gpio;       // → specialmodule
wire        quirk_rtc;
wire        quirk_memory_remap; // → memory_remap
wire        quirk_tilt;       // → tilt_enable, sensor bridge tilt mode
wire        quirk_gyro;       // → sensor bridge gyro mode (GPIO forwarding)
wire        quirk_sdiag;      // → sensor diagnostic ROM (bridge registers)

cart_quirks quirks (
    .clk           ( clk_sys ),
    .cart_id       ( detected_cart_id ),
    .valid         ( det_cart_id_valid ),
    .sram_quirk    ( quirk_sram ),
    .gpio_quirk    ( quirk_gpio ),
    .rtc_quirk     ( quirk_rtc ),
    .tilt_quirk    ( quirk_tilt ),
    .gyro_quirk    ( quirk_gyro ),
    .sensor_diag   ( quirk_sdiag ),
    .solar_quirk   (),
    .memory_remap  ( quirk_memory_remap ),
    .sprite_quirk  ()
);

wire        det_flash_1m_1x;
wire        quirk_sram_1x;
wire        quirk_gpio_1x;
wire        quirk_memory_remap_1x;
wire        quirk_tilt_1x;
wire [24:0] max_rom_addr_1x;

synch_3 flash_1m_to_1x(det_flash_1m, det_flash_1m_1x, clk_gba_exec);
synch_3 quirk_sram_to_1x(quirk_sram, quirk_sram_1x, clk_gba_exec);
synch_3 quirk_gpio_to_1x(quirk_gpio, quirk_gpio_1x, clk_gba_exec);
synch_3 quirk_tilt_to_1x(quirk_tilt, quirk_tilt_1x, clk_gba_exec);
synch_3 quirk_remap_to_1x(quirk_memory_remap, quirk_memory_remap_1x, clk_gba_exec);
synch_3 #(.WIDTH(25)) max_rom_to_1x(max_rom_addr, max_rom_addr_1x, clk_gba_exec);

`ifdef GBA_SENSOR
// Sensor build without the cartridge RTC, to make room for edgba_bridge.
// None of the sensor games has a clock. RTC games see a dead battery and
// slot 11 stays empty.
localparam logic GBA_RTC_ENABLE = 1'b0;
wire        rtc_load_reset_n = pll_core_locked && !new_dataslot_load_start;
wire        rtc_save_loaded = 1'b1;
wire        rtc_sidecar_valid = 1'b0, rtc_legacy_valid = 1'b0;
wire [31:0] rtc_timestamp_out;
wire [41:0] rtc_savedtime_out;
wire [73:0] rtc_loaded_1x = 74'd0;
wire        rtc_save_loaded_1x = 1'b0;
wire [31:0] rtc_epoch_1x = 32'd0;
wire        rtc_new_1x = 1'b0;
assign      rtc_unload_word = 16'd0;
`else
localparam logic GBA_RTC_ENABLE = 1'b1;
// ---- RTC Clock Domain Crossing ----
// Pocket OS sends RTC via bridge command 0x0090 (clk_74a domain).
// CDC epoch seconds to the 6x service domain.
wire [31:0] rtc_epoch_s;
wire        rtc_new_s;

sync_fifo #(.WIDTH(32)) rtc_sync (
    .clk_write   ( clk_74a ),
    .clk_read    ( clk_sys ),
    .write_en    ( rtc_valid ),
    .data        ( rtc_epoch_seconds ),
    .data_s      ( rtc_epoch_s ),
    .write_en_s  ( rtc_new_s )
);

// CDC for Pocket BCD date/time (used as fallback when no save RTC exists)
wire [63:0] rtc_bcd_s;
wire        rtc_bcd_new_s;

sync_fifo #(.WIDTH(64)) rtc_bcd_sync (
    .clk_write   ( clk_74a ),
    .clk_read    ( clk_sys ),
    .write_en    ( rtc_valid ),
    .data        ( {rtc_date_bcd, rtc_time_bcd} ),
    .data_s      ( rtc_bcd_s ),
    .write_en_s  ( rtc_bcd_new_s )
);

// ---- RTC Persistence ----
// Slot 10 remains cart-save data only. Slot 11 is a fixed 16-byte RTC record;
// legacy slot-10 footers are imported for migration but never exported there.

// RTC outputs from gba_top (active during gameplay)
wire [31:0] rtc_timestamp_out;
wire [41:0] rtc_savedtime_out;

// Track whether OS has sent RTC epoch time (0x0090 arrives AFTER 0x008F/allcomplete)
// Each asset-load phase needs its own record and host-time completion. A core
// reset or state load must leave persistence alone; only a new game clears it.
wire rtc_load_reset_n = pll_core_locked && !new_dataslot_load_start;
reg rtc_epoch_received;
always @(posedge clk_sys) begin
    if (!rtc_load_reset_n)
        rtc_epoch_received <= 0;
    else if (rtc_new_s)
        rtc_epoch_received <= 1;
end

// Track whether Pocket BCD date/time has arrived (for fallback when no save RTC)
reg rtc_bcd_received;
always @(posedge clk_sys) begin
    if (!rtc_load_reset_n)
        rtc_bcd_received <= 0;
    else if (rtc_bcd_new_s)
        rtc_bcd_received <= 1;
end

wire [41:0] rtc_pocket_savedtime = {
    rtc_bcd_s[55:48],
    rtc_bcd_s[44:40],
    rtc_bcd_s[37:32],
    rtc_bcd_s[26:24],
    rtc_bcd_s[21:16],
    rtc_bcd_s[14:8],
    rtc_bcd_s[6:0]
};

wire [31:0] rtc_loaded_timestamp;
wire [41:0] rtc_loaded_savedtime;
wire rtc_load_complete;
wire rtc_sidecar_valid, rtc_legacy_valid;

rtc_persistence rtc_store (
    .clk                    ( clk_sys ),
    .reset_n                ( rtc_load_reset_n ),
    .loader_accept          ( save_loader_wr ),
    .loader_addr            ( save_loader_addr ),
    .loader_data            ( save_loader_data ),
    .save_size              ( save_size_sys ),
    .finalize_load          ( loader_drained && rtc_epoch_received && rtc_bcd_received ),
    .host_epoch             ( rtc_epoch_s ),
    .host_savedtime         ( rtc_pocket_savedtime ),
    .loaded_timestamp       ( rtc_loaded_timestamp ),
    .loaded_savedtime       ( rtc_loaded_savedtime ),
    .load_complete          ( rtc_load_complete ),
    .sidecar_record_valid   ( rtc_sidecar_valid ),
    .legacy_record_valid    ( rtc_legacy_valid )
);

reg rtc_save_loaded;
always @(posedge clk_sys) begin
    if (!rtc_load_reset_n)
        rtc_save_loaded <= 0;
    else if (rtc_load_complete && rtc_epoch_received)
        rtc_save_loaded <= 1;
end

wire [73:0] rtc_live_sys;
synch_3 #(.WIDTH(74)) rtc_live_sync(
    {rtc_timestamp_out, rtc_savedtime_out}, rtc_live_sys, clk_sys);

rtc_export rtc_exporter (
    .clk                    ( clk_sys ),
    .reset_n                ( rtc_load_reset_n ),
    .load_complete          ( rtc_load_complete ),
    .loaded_timestamp       ( rtc_loaded_timestamp ),
    .loaded_savedtime       ( rtc_loaded_savedtime ),
    .rtc_save_loaded        ( rtc_save_loaded ),
    .live_timestamp         ( rtc_live_sys[73:42] ),
    .live_savedtime         ( rtc_live_sys[41:0] ),
    .unloader_accept        ( rtc_read ),
    .unloader_addr          ( save_unloader_addr ),
    .unloader_word          ( rtc_unload_word )
);

// The payload is held after load_complete; synchronize the bundle and delay
// its valid flag so the RTC never consumes a partially crossed record.
wire [73:0] rtc_loaded_1x;
wire rtc_save_loaded_1x;
synch_3 #(.WIDTH(74)) rtc_loaded_sync(
    {rtc_loaded_timestamp, rtc_loaded_savedtime}, rtc_loaded_1x, clk_gba_exec);
synch_3 rtc_loaded_valid_sync(rtc_save_loaded, rtc_save_loaded_1x, clk_gba_exec);
wire [31:0] rtc_epoch_1x;
wire rtc_new_1x;
sync_fifo #(.WIDTH(32)) rtc_epoch_to_1x (
    .clk_write(clk_sys), .clk_read(clk_gba_exec),
    .write_en(rtc_new_s), .data(rtc_epoch_s),
    .data_s(rtc_epoch_1x), .write_en_s(rtc_new_1x)
);
`endif

// ---- Boot status crossing into the GBA clock domain ----
wire dataslot_allcomplete_1x;
synch_3 s_allcomplete_1x(dataslot_allcomplete, dataslot_allcomplete_1x, clk_gba_exec);
wire save_data_loaded_1x;
synch_3 s_save_data_loaded_1x(save_data_received, save_data_loaded_1x, clk_gba_exec);
// Only SD games need the emulated save area initialized. slot_loaded
// includes the BIOS fence, ROM header check and final SDRAM write drain.
wire boot_ready = cart_mode ? slot_loaded : save_sdram_init_done;
wire boot_ready_1x;
synch_3 s_boot_ready_1x(boot_ready, boot_ready_1x, clk_gba_exec);

// ---- GBA Reset ----
// Keep the guest in reset until both APF and the selected boot path finish.
// reset_n is in clk_74a domain — synchronize to clk_gba_exec before use.
wire reset_n_s;
synch_3 s_reset_n(reset_n, reset_n_s, clk_gba_exec);

wire core_reset_s;
synch_3 s_core_reset(core_reset, core_reset_s, clk_gba_exec);

assign reset_gba = ff_reset_hold | ~pll_core_locked | ~dataslot_allcomplete_1x |
                 ~boot_ready_1x | ~reset_n_s | core_reset_s;

// tie off SRAM — inactive
assign sram_a = 'h0;
assign sram_dq = {16{1'bZ}};
assign sram_oe_n  = 1;
assign sram_we_n  = 1;
assign sram_ub_n  = 1;
assign sram_lb_n  = 1;

assign dbg_tx = 1'bZ;
assign user1 = 1'bZ;
assign aux_scl = 1'bZ;
assign vpll_feed = 1'bZ;


// ============================================================
// Section 1: PLL & Clock Generation
// ============================================================

wire    clk_gba_6x;         // 100.663296 MHz — cart/SDRAM/service domain
wire    clk_sdram_phase;    // 100.663296 MHz, ~248 deg (6831 ps) — SDRAM clock
wire    clk_gba_native;     // Fixed 16.777216 MHz reference for RTC, link and turbo
wire    clk_gba_fast;       // Fixed 33.554432 MHz
wire    clk_gba_exec;         // Selected clock for the GBA's clk1x ports and *_1x signals
wire    clk_sys = clk_gba_6x;
wire    clk_sys_90 = clk_sdram_phase;
wire    clk_vid;            // 8.388608 MHz — video pixel clock (2× GBA dot clock)
wire    clk_vid_90;         // 8.388608 MHz, 90 deg — video DDR
wire    pll_core_locked;
wire    pll_core_locked_s;
synch_3 s01(pll_core_locked, pll_core_locked_s, clk_74a);

mf_pllbase mp1 (
    .refclk     ( clk_74a ),
    .rst        ( 0 ),
    .outclk_0   ( clk_gba_6x ),
    .outclk_1   ( clk_sdram_phase ),
    .outclk_2   ( clk_vid ),
    .outclk_3   ( clk_vid_90 ),
    .outclk_4   ( clk_gba_native ),
    .outclk_5   ( clk_gba_fast ),
    .locked     ( pll_core_locked )
);


// ============================================================
// Input zero clocks the vendor selector through its power-up state.
clock_mux_vendor ff_clock_mux (
    .inclk({clk_gba_fast,clk_gba_native,1'b0,clk_74a}),
    .clkselect({1'b1,ff_select}), .ena(pll_core_locked), .outclk(clk_gba_exec)
);

// Section 2: Bridge Command Handler
// ============================================================

wire            reset_n;
wire    [31:0]  cmd_bridge_rd_data;

// The ingress FIFO can hold only eight APF writes. Keep the host in boot
// until SDRAM can accept a stream, even if the PLL locks immediately.
wire            sdram_ready_74a;
synch_3 s_sdram_ready(.i(sdram_ready), .o(sdram_ready_74a), .clk(clk_74a));
wire            status_boot_done  = pll_core_locked_s && sdram_ready_74a;
wire            status_setup_done = status_boot_done;
wire            status_running    = reset_n;

wire            dataslot_requestread;
wire    [15:0]  dataslot_requestread_id;
// APF serializes commands. Before 0x008F, reject a canceled import so
// the read cannot block the command that would release it. After 0x008F
// the copy runs independently, so a quick exit can wait for it to finish.
wire            slot10_read = !cart_selected && dataslot_requestread_id == 16'd10;
wire            slot11_read = !cart_selected && dataslot_requestread_id == 16'd11;
wire            dataslot_requestread_ack = dataslot_requestread &&
    (!slot10_read || !slot_load_complete || save_ready_74a);
// The clock requires a separate 0x0090 command. Reject early RTC reads
// instead of waiting for a command the host cannot send while we are busy.
wire            dataslot_requestread_ok = (!slot10_read || slot10_read_ready) &&
                                          (!slot11_read || slot11_read_ready);

wire            dataslot_requestwrite;
wire    [15:0]  dataslot_requestwrite_id;
wire    [31:0]  dataslot_requestwrite_size;
wire            dataslot_requestwrite_ack = status_boot_done;
wire            dataslot_requestwrite_ok = 1;

wire            dataslot_update;
wire    [15:0]  dataslot_update_id;
wire    [31:0]  dataslot_update_size;

wire            dataslot_allcomplete;

wire    [31:0]  rtc_epoch_seconds;
wire    [31:0]  rtc_date_bcd;
wire    [31:0]  rtc_time_bcd;
wire            rtc_valid;

wire            slot_invalid_74a;
synch_3 slot_invalid_sync(.i(slot_invalid), .o(slot_invalid_74a), .clk(clk_74a));
wire            savestate_supported = !cart_selected || (cart_powered && !slot_invalid_74a);
wire    [31:0]  savestate_addr = 32'h40000000;
wire    [31:0]  savestate_size = 32'h60D18;       // 0x18346 addr-units × 4 bytes
wire    [31:0]  savestate_maxloadsize = 32'h60D18;

wire            savestate_start;
wire            savestate_start_ack;
wire            savestate_start_busy;
wire            savestate_start_ok;
wire            savestate_start_err;

wire            savestate_load;
wire            savestate_load_ack;
wire            savestate_load_busy;
wire            savestate_load_ok;
wire            savestate_load_err;

wire            osnotify_inmenu;

wire    [9:0]   datatable_addr;
wire            datatable_wren;
wire    [31:0]  datatable_data;
wire    [31:0]  datatable_q;

// Datatable Port A alternates between the save and RTC slot lengths.
reg  [9:0]  datatable_addr_r;
reg         datatable_wren_r;
reg  [31:0] datatable_data_r;

assign datatable_addr = datatable_addr_r;
assign datatable_wren = datatable_wren_r;
assign datatable_data = datatable_data_r;

core_bridge_cmd icb (

    .clk                    ( clk_74a ),
    .reset_n                ( reset_n ),
    .cart_selected          ( cart_selected ),
    .cart_powered           ( cart_powered ),

    .bridge_endian_little   ( bridge_endian_little ),
    .bridge_addr            ( bridge_addr ),
    .bridge_rd              ( bridge_rd ),
    .bridge_rd_data         ( cmd_bridge_rd_data ),
    .bridge_wr              ( bridge_wr ),
    .bridge_wr_data         ( bridge_wr_data ),

    .status_boot_done       ( status_boot_done ),
    .status_setup_done      ( status_setup_done ),
    .status_running         ( status_running ),

    .dataslot_requestread       ( dataslot_requestread ),
    .dataslot_requestread_id    ( dataslot_requestread_id ),
    .dataslot_requestread_ack   ( dataslot_requestread_ack ),
    .dataslot_requestread_ok    ( dataslot_requestread_ok ),

    .dataslot_requestwrite      ( dataslot_requestwrite ),
    .dataslot_requestwrite_id   ( dataslot_requestwrite_id ),
    .dataslot_requestwrite_size ( dataslot_requestwrite_size ),
    .dataslot_requestwrite_ack  ( dataslot_requestwrite_ack ),
    .dataslot_requestwrite_ok   ( dataslot_requestwrite_ok ),

    .dataslot_update            ( dataslot_update ),
    .dataslot_update_id         ( dataslot_update_id ),
    .dataslot_update_size       ( dataslot_update_size ),

    .dataslot_allcomplete   ( dataslot_allcomplete ),

    .rtc_epoch_seconds      ( rtc_epoch_seconds ),
    .rtc_date_bcd           ( rtc_date_bcd ),
    .rtc_time_bcd           ( rtc_time_bcd ),
    .rtc_valid              ( rtc_valid ),

    .savestate_supported    ( savestate_supported ),
    .savestate_addr         ( savestate_addr ),
    .savestate_size         ( savestate_size ),
    .savestate_maxloadsize  ( savestate_maxloadsize ),

    .savestate_start        ( savestate_start ),
    .savestate_start_ack    ( savestate_start_ack ),
    .savestate_start_busy   ( savestate_start_busy ),
    .savestate_start_ok     ( savestate_start_ok ),
    .savestate_start_err    ( savestate_start_err ),

    .savestate_load         ( savestate_load ),
    .savestate_load_ack     ( savestate_load_ack ),
    .savestate_load_busy    ( savestate_load_busy ),
    .savestate_load_ok      ( savestate_load_ok ),
    .savestate_load_err     ( savestate_load_err ),

    .osnotify_inmenu        ( osnotify_inmenu ),

    // Only the host initiates file transfers in this core.
    .target_dataslot_read       ( 1'b0 ),
    .target_dataslot_write      ( 1'b0 ),
    .target_dataslot_getfile    ( 1'b0 ),
    .target_dataslot_openfile   ( 1'b0 ),
    .target_dataslot_ack        (),
    .target_dataslot_done       (),
    .target_dataslot_err        (),
    .target_dataslot_id         ( 16'd0 ),
    .target_dataslot_slotoffset ( 32'd0 ),
    .target_dataslot_bridgeaddr ( 32'd0 ),
    .target_dataslot_length     ( 32'd0 ),
    .target_buffer_param_struct ( 32'd0 ),
    .target_buffer_resp_struct  ( 32'd0 ),

    .datatable_addr         ( datatable_addr ),
    .datatable_wren         ( datatable_wren ),
    .datatable_data         ( datatable_data ),
    .datatable_q            ( datatable_q )

);

// A new game/data load can stream slots in any order. Reset save-import
// bookkeeping at the start of the host write phase, not at ROM word 0, so an
// already-loaded save slot is not forgotten if Pocket streams save before ROM.
// APF 0x0082 writes assets into the core; 0x0080 reads saves out on exit.
// Export must never reset this bookkeeping or restart the save-memory clear.
reg dataslot_write_phase_74a;
// Reads clear dataslot_allcomplete. Remember its edge across repeated
// reads, but never reuse a level left high across a loss of PLL lock.
reg previous_allcomplete = 1'b0;
always @(posedge clk_74a) begin
    previous_allcomplete <= dataslot_allcomplete;
    if (!pll_core_locked_s || dataslot_requestwrite)
        slot_load_complete <= 1'b0;
    else if (dataslot_allcomplete && !previous_allcomplete)
        slot_load_complete <= 1'b1;

    if (~pll_core_locked_s) begin
        dataslot_write_phase_74a <= 1'b0;
    end else if (dataslot_allcomplete) begin
        dataslot_write_phase_74a <= 1'b0;
    end else if (dataslot_requestwrite) begin
        dataslot_write_phase_74a <= 1'b1;
    end
end

wire dataslot_write_phase_s;
synch_3 s_dataslot_write_phase(dataslot_write_phase_74a, dataslot_write_phase_s, clk_sys);

reg dataslot_write_phase_s_1;
always @(posedge clk_sys) begin
    if (~pll_core_locked) begin
        dataslot_write_phase_s_1 <= 1'b0;
    end else begin
        dataslot_write_phase_s_1 <= dataslot_write_phase_s;
    end
end

assign new_dataslot_load_start = dataslot_write_phase_s & ~dataslot_write_phase_s_1;


// ============================================================
// Section 3: Bridge Read Mux
// ============================================================

wire [31:0] ss_bridge_rd_data;

always @(*) begin
    casez (bridge_addr[31:24])
        8'h2?: bridge_rd_data = save_read_allowed ? save_read_bridge_data : 32'd0;
        8'h4?: bridge_rd_data = ss_bridge_rd_data;
        8'hF8: bridge_rd_data = cmd_bridge_rd_data;
        default: bridge_rd_data = 32'd0;
    endcase
end


// ---- Datatable write: communicate SD save and RTC sizes to Pocket OS ----

// CDC: detected save/RTC characteristics from clk_sys → clk_74a.
wire save_128k_74a;
synch_3 save_size_sync (
    .i   ( save_128k ),
    .o   ( save_128k_74a ),
    .clk ( clk_74a )
);

// The cartridge lookup is registered and holds its old result until the
// next header arrives. Qualify it with the matching title's delayed valid.
// An imported clock record counts as evidence of RTC use. Host time alone
// initializes every game and must not cause a sidecar to be created.
reg rtc_id_valid, rtc_identified;
always @(posedge clk_sys) begin
    rtc_id_valid <= rtc_load_reset_n && det_cart_id_valid;
    rtc_identified <= GBA_RTC_ENABLE && rtc_load_reset_n && ((rtc_id_valid && quirk_rtc) ||
                      (rtc_save_loaded && (rtc_sidecar_valid || rtc_legacy_valid)));
end
wire rtc_identified_74a, rtc_inuse_1x, rtc_inuse_74a;
synch_3 rtc_identified_sync(rtc_identified, rtc_identified_74a, clk_74a);
synch_3 rtc_inuse_sync(rtc_inuse_1x, rtc_inuse_74a, clk_74a);
// rtc_save_loaded rises when rtc_export captures its first qualified pair.
synch_3 rtc_ready_sync(rtc_save_loaded, rtc_ready_74a, clk_74a);

// Pocket reads the slot lengths again at flush, so a detected RTC can
// enable slot 11 during play. Size slot 10 from the ROM and imported file:
//   save_128k  -> 131072 (128K Flash packed save file)
//   default    -> 65536 (covers SRAM 32K, Flash 64K, EEPROM 8K packed files)
// sram_quirk games still get 64 KB: the quirk only disables SRAM/Flash at 0xE,
// but many (e.g. Dragon Ball Z titles) use EEPROM at 0xD for actual saves.
// Export packs runtime SDRAM save bytes. RTC uses a separate fixed-size slot.
wire        rtc_active = rtc_identified_74a || (slot_load_complete && rtc_inuse_74a);
wire [31:0] save_size_bytes = save_128k_74a ? 32'h0002_0000 : 32'h0001_0000;
wire [31:0] rtc_size_bytes = rtc_active ? 32'd16 : 32'd0;

// Refresh both lengths because Pocket OS can overwrite them via port B.
// Physical cartridges handle their own save and RTC, including at quit.
reg datatable_rtc_phase;
always @(posedge clk_74a) begin
    if (~pll_core_locked_s) begin
        datatable_addr_r <= 10'd0;
        datatable_data_r <= 32'd0;
        datatable_wren_r <= 1'b0;
        datatable_rtc_phase <= 1'b0;
    end else begin
        datatable_rtc_phase <= ~datatable_rtc_phase;
        datatable_addr_r <= datatable_rtc_phase ? 10'd7 : 10'd5;
        datatable_data_r <= cart_selected ? 32'd0 :
                            datatable_rtc_phase ? rtc_size_bytes : save_size_bytes;
        datatable_wren_r <= 1'b1;
    end
end


// ---- Interact menu config registers (clk_74a domain) ----
reg [1:0] ff_mode = 0;    // 0 = Hold, 1 = Toggle, 2 = Disabled
reg ff_audio = 0;         // Play the accelerated stereo mix during fast-forward
reg [1:0] turbo_mode = 0; // 0 = Disabled, 1 = Turbo A, 2 = Turbo B
reg [2:0] color_mode = 0; // 0 = Off, 1 = GBA 2.2, 2 = GBA 1.6, 3 = NDS 1.6, 4 = VBA 1.4
reg sensor_cart = 1'b1;   // 0 = Off, 1 = EverDrive GBA PRO sensors for SD tilt/gyro games

reg [13:0] reset_counter = 0;
wire       core_reset = (reset_counter != 0);

always @(posedge clk_74a) begin
    if (reset_counter != 0)
        reset_counter <= reset_counter - 1'b1;

    if (bridge_wr) begin
        case (bridge_addr)
        32'hF0000000: reset_counter <= 14'd8000;  // ~108 us at 74.25 MHz
        32'h80: ff_mode        <= bridge_wr_data[1:0];
        32'h88: turbo_mode     <= bridge_wr_data[1:0];
        32'h90: color_mode <= (bridge_wr_data <= 32'd4) ? bridge_wr_data[2:0] : 3'd0;
        32'h94: ff_audio       <= bridge_wr_data[0];
        32'h98: sensor_cart    <= bridge_wr_data[0];
        default: ;
        endcase
    end
end

// The fast-forward supervisor runs on the fixed service clock.
wire ff_audio_s;
synch_3 ff_audio_sync(ff_audio, ff_audio_s, clk_sys);

// ---- Synchronize remaining settings into the selected execution domain ----
wire [1:0] ff_mode_s;
synch_3 #(.WIDTH(2)) ff_mode_sync(ff_mode, ff_mode_s, clk_gba_exec);

wire [1:0] turbo_mode_s;
synch_3 #(.WIDTH(2)) turbo_mode_sync(turbo_mode, turbo_mode_s, clk_gba_exec);


wire [2:0] color_mode_s;
synch_3 #(.WIDTH(3)) color_mode_sync(color_mode, color_mode_s, clk_gba_exec);

// ---- EverDrive GBA PRO sensor bridge (clk_74a domain) ----
// For games loaded from SD: tilt games (KYG, KHP) get the cart's tilt
// registers polled into tilt_x/y, the gyro game (RZW) gets its GPIO port
// forwarded to the cart, and the diagnostic ROM (XEDT) drives the bridge by
// hand. APF settles the slot owner before Reset Exit, so wait for that.
`ifdef GBA_SENSOR
wire [2:0] edb_quirk_74;
synch_3 #(.WIDTH(3)) edb_quirk_sync({quirk_sdiag, quirk_gyro, quirk_tilt}, edb_quirk_74, clk_74a);

// Let a rumble write finish before taking the slot. After giving up (no cart
// answered) the bridge stays enabled, but hands the slot back so a DS Rumble
// Pak still works for WarioWare.
wire edb_gave_up;
wire edb_allowed = sensor_cart && (|edb_quirk_74) && reset_n && !cart_selected && cart_powered;
reg  edb_enable = 1'b0;
always @(posedge clk_74a) edb_enable <= edb_allowed && (edb_enable || !wr_busy);
assign edb_want = edb_allowed && !edb_gave_up;
assign edb_own  = edb_enable && !edb_gave_up;

wire        edb_req_s, edb_rnw_s, edb_done_s;
wire  [7:0] edb_addr_s;
wire [15:0] edb_wdata_s, edb_rdata_s;
wire        edb_host_req, edb_host_rnw, edb_host_ack;
wire  [7:0] edb_host_addr;
wire [15:0] edb_host_wdata, edb_host_rdata;
wire        edb_gpio_fwd, edb_tilt_valid, edb_tilt_update;
wire [11:0] edb_tilt_x, edb_tilt_y;

edgba_host_cdc edb_host_cdc (
    .clk_sys    ( clk_sys ),
    .sys_req    ( edb_req_s ),
    .sys_rnw    ( edb_rnw_s ),
    .sys_addr   ( edb_addr_s ),
    .sys_wdata  ( edb_wdata_s ),
    .sys_done   ( edb_done_s ),
    .sys_rdata  ( edb_rdata_s ),
    .clk_br     ( clk_74a ),
    .host_req   ( edb_host_req ),
    .host_rnw   ( edb_host_rnw ),
    .host_addr  ( edb_host_addr ),
    .host_wdata ( edb_host_wdata ),
    .host_ack   ( edb_host_ack ),
    .host_rdata ( edb_host_rdata )
);

edgba_bridge edb (
    .clk         ( clk_74a ),
    .enable      ( edb_enable ),
    .auto_setup  ( ~edb_quirk_74[2] ),
    .cfg_tilt    ( edb_quirk_74[0] ),
    .cfg_gyro    ( edb_quirk_74[1] ),
    .diag        ( edb_quirk_74[2] ),
    .host_req    ( edb_host_req ),
    .host_rnw    ( edb_host_rnw ),
    .host_addr   ( edb_host_addr ),
    .host_wdata  ( edb_host_wdata ),
    .host_ack    ( edb_host_ack ),
    .host_rdata  ( edb_host_rdata ),
    .ready       (),
    .gave_up     ( edb_gave_up ),
    .gpio_fwd    ( edb_gpio_fwd ),
    .tilt_x      ( edb_tilt_x ),
    .tilt_y      ( edb_tilt_y ),
    .tilt_valid  ( edb_tilt_valid ),
    .tilt_update ( edb_tilt_update ),
    .ad_out      ( edb_ad_out ),
    .ad_oe       ( edb_ad_oe ),
    .ad_in       ( {cart_tran_bank2, cart_tran_bank3} ),
    .ahi_out     ( edb_ahi_out ),
    .ahi_oe      ( edb_ahi_oe ),
    .ahi_in      ( cart_tran_bank1 ),
    .cs_n        ( edb_cs_n ),
    .rd_n        ( edb_rd_n ),
    .wr_n        ( edb_wr_n ),
    .cs2_n       ( edb_cs2_n ),
    .phi         ( edb_phi )
);

wire edb_gpio_fwd_s;
synch_3 edb_gpio_fwd_sync(edb_gpio_fwd, edb_gpio_fwd_s, clk_sys);
// The diagnostic registers answer even when the bridge is off, so the ROM
// can report it. Never in Play Cartridge mode.
wire edb_window_s = quirk_sdiag && !cart_mode;

wire        edb_tilt_valid_s;
wire [11:0] edb_tilt_x_s, edb_tilt_y_s;
edgba_tilt_cdc edb_tilt_cdc (
    .clk_br  ( clk_74a ),
    .update  ( edb_tilt_update ),
    .valid   ( edb_tilt_valid ),
    .x       ( edb_tilt_x ),
    .y       ( edb_tilt_y ),
    .clk_dst ( clk_sys ),
    .valid_s ( edb_tilt_valid_s ),
    .x_s     ( edb_tilt_x_s ),
    .y_s     ( edb_tilt_y_s )
);
`else
// Full build: no bridge, the slot is only used by Play Cartridge and rumble.
assign edb_want = 1'b0;
assign edb_own  = 1'b0;
assign {edb_ad_out, edb_ahi_out, edb_ad_oe, edb_ahi_oe} = 26'd0;
assign {edb_cs_n, edb_rd_n, edb_wr_n, edb_cs2_n, edb_phi} = 5'b11110;
wire        edb_req_s, edb_rnw_s;
wire  [7:0] edb_addr_s;
wire [15:0] edb_wdata_s;
wire        edb_done_s = 1'b0;
wire [15:0] edb_rdata_s = 16'd0;
wire        edb_gpio_fwd_s = 1'b0, edb_window_s = 1'b0, edb_tilt_valid_s = 1'b0;
wire [11:0] edb_tilt_x_s = 12'h3A0, edb_tilt_y_s = 12'h3A0;
`endif

// ============================================================
// Section 4: Video Output — framebuffer + raster scan
// ============================================================

// Video clock: clk_vid (8.388608 MHz = 2× GBA dot clock) with DDR 90° phase
assign video_rgb_clock    = clk_vid;
assign video_rgb_clock_90 = clk_vid_90;

// Pixel interface — driven by gba_top
wire [15:0] pixel_out_addr;
wire [17:0] pixel_out_data;
wire        pixel_out_we;
wire        video_busy, video_busy_s;
wire        game_sleep, game_sleep_vid;
synch_3 video_wait_sync (video_busy, video_busy_s, clk_sys);
synch_3 game_sleep_sync (.i(game_sleep), .o(game_sleep_vid), .clk(clk_vid));

// Display only. These slowly changing bits never feed the loader or CPU.
// A selected slot isn't enabled until APF releases reset.
wire cart_error = slot_invalid || (reset_n_sys && !slot_requested);
wire [9:0] cart_video;
synch_3 #(.WIDTH(10)) cart_video_sync (
    .i({cart_mode && !slot_loaded, cart_error, slot_progress}),
    .o(cart_video), .clk(clk_vid)
);

video_adapter video_out (
    .clk_sys    ( clk_gba_exec ),
    .clk_vid    ( clk_vid ),
    .reset      ( ~pll_core_locked ),
    .fast_forward ( ff_select ),
    .defer_fast ( video_busy ),
    .cart_video ( cart_video ),
    .game_sleep ( game_sleep_vid ),

    .pixel_addr ( pixel_out_addr ),
    .pixel_data ( pixel_out_data ),
    .pixel_we   ( pixel_out_we ),

    .video_rgb  ( video_rgb ),
    .video_de   ( video_de ),
    .video_vs   ( video_vs ),
    .video_hs   ( video_hs ),
    .video_skip ( video_skip )
);


// ============================================================
// Section 5: Audio Output — audio_mixer with DC blocker
// GBA outputs 16-bit signed PCM stereo; audio_mixer handles
// filtering, clock-domain crossing, and I2S encoding.
// ============================================================

// Audio outputs — driven by gba_top
wire [15:0] sound_out_left;
wire [15:0] sound_out_right;
wire ff_mute;

audio_mixer #(
    .DW     ( 16 ),
    .STEREO ( 1 )
) audio_out (
    .clk_74b    ( clk_74a ),
    .clk_audio  ( clk_gba_exec ),
    .reset      ( reset_gba ),
    .vol_att    ( 4'd0 ),
    .mix        ( 2'd0 ),
    .is_signed  ( 1'b1 ),
    .core_l     ( ff_mute ? 16'h0 : sound_out_left ),
    .core_r     ( ff_mute ? 16'h0 : sound_out_right ),
    .audio_mclk ( audio_mclk ),
    .audio_lrck ( audio_lrck ),
    .audio_dac  ( audio_dac )
);


// ============================================================
// Section 6: Input Mapping
// Pocket cont1_key → GBA buttons (active-high for gba_top KeyX ports)
// ============================================================

// Synchronize cont1_key from clk_74a into the selected execution domain
wire [31:0] cont1_key_s;
synch_3 #(.WIDTH(32)) cont1_sync (
    .i   ( cont1_key ),
    .o   ( cont1_key_s ),
    .clk ( clk_gba_exec )
);

// GBA buttons — active-high (1 = pressed), matching gba_top.vhd Key* ports
// Pocket cont1_key is also active-high, so no inversion needed
// Pocket bitmap: [0]=up [1]=down [2]=left [3]=right [4]=A [5]=B [6]=X [7]=Y [8]=L1 [9]=R1 [14]=sel [15]=start

// X button (bit 6) — Turbo, not a GBA button
wire x_button = cont1_key_s[6];

// Use the fixed native reference to keep turbo at 48 presses/sec
// (16.777216 MHz * 6 / 2^21) at either execution speed.
reg [20:0] turbo_counter = 0;
always @(posedge clk_gba_native)
    turbo_counter <= turbo_counter + 21'd6;

wire turbo_pulse = turbo_counter[20];
wire turbo_a = (turbo_mode_s == 2'd1) && x_button && turbo_pulse;
wire turbo_b = (turbo_mode_s == 2'd2) && x_button && turbo_pulse;

wire key_a      = cont1_key_s[4] | turbo_a;
wire key_b      = cont1_key_s[5] | turbo_b;
wire key_select = cont1_key_s[14];
wire key_start  = cont1_key_s[15];
wire key_up     = cont1_key_s[0];
wire key_down   = cont1_key_s[1];
wire key_left   = cont1_key_s[2];
wire key_right  = cont1_key_s[3];
wire key_r      = cont1_key_s[9];
wire key_l      = cont1_key_s[8];

// Y button (bit 7) — Fast Forward, not a GBA button
// Hold mode: active while button pressed
// Toggle mode: press toggles on/off
// Disabled mode: fast forward button does nothing
wire ff_button = cont1_key_s[7];

reg ff_button_prev = 0;
reg ff_toggle_state = 0;

always @(posedge clk_gba_exec) begin
    ff_button_prev <= ff_button;
    // Rising edge of button press toggles the state
    if (reset_gba || ff_mode_s != 2'd1)
        ff_toggle_state <= 1'b0;
    else if (ff_button && !ff_button_prev)
        ff_toggle_state <= ~ff_toggle_state;
end

wire fast_forward_requested = (ff_mode_s == 2'd2) ? 1'b0 :            // Disabled
                              (ff_mode_s == 2'd1) ? ff_toggle_state :  // Toggle
                              ff_button;                               // Hold (default)

// ============================================================
// Section 7: GBA Core Instantiation
// ============================================================

// The state engine runs at 1x; APF/storage service runs at 6x.
wire ss_save, ss_load, ss_busy, ss_load_done, ss_loading;
wire [63:0] ss_din, ss_dout;
wire [25:0] ss_addr;
wire [7:0] ss_be;
wire ss_rnw, ss_req, ss_ack;
wire state_save_1x, state_load_1x, state_pause_1x, state_busy_1x, state_done_1x;
wire [63:0] state_din_1x, state_dout_1x;
wire [25:0] state_addr_1x;
wire [7:0] state_be_1x;
wire state_rnw_1x, state_req_1x, state_ack_1x;

// APF can upload the wake image immediately after Reset Exit, while the
// save import or physical ROM copy is still running. Both boot writers
// yield to reserved staging writes. Delay playback until the guest is ready.
wire ss_reset = !pll_core_locked || !reset_n_sys || core_reset_s ||
                new_dataslot_load_start || (cart_mode && (!slot_requested || slot_invalid));
reg [3:0] guest_starting = 4'hf;
always @(posedge clk_sys)
    guest_starting <= {guest_starting[2:0], reset_gba};
wire state_engine_busy = ss_busy || guest_starting[3];
wire state_wr_blocked = sdram_wr_pending || rom_loader_wr || save_init_wr_req || !sdram_ready;

// The last entry captured is the first read on restore. Translate only
// this header so SD states and the fixed APF byte count stay unchanged.
// Keep 4731 for unbanked direct saves. The native wrapper uses 4732/4733
// for bank 0/1 and 4734 before a bank selection. Pass those tags through
// only after checking the same game code, revision and checksum.
// An invalid header makes the native engine abort before writing any RAM.
reg [15:0] cart_revision;
always @(posedge clk_sys)
    if (slot_rom_wr && slot_index == 24'h5e) cart_revision <= slot_rom_data;
wire cart_header = cart_mode && ss_addr == 0;
wire [47:0] cart_state_id = {cart_revision, detected_cart_id};
function automatic banked_cart_tag(input [15:0] tag);
    banked_cart_tag = tag == 16'h4732 || tag == 16'h4733 || tag == 16'h4734;
endfunction
wire [15:0] cart_tag = banked_cart_tag(ss_din[63:48]) ? ss_din[63:48] : 16'h4731;
wire [63:0] state_capture_data = cart_header ? {cart_tag, cart_state_id} : ss_din;
wire [63:0] state_restore_data = !cart_header ? ss_dout :
                               ss_dout[47:0] != cart_state_id ? 64'd0 :
                               ss_dout[63:48] == 16'h4731 ? 64'h47424131_00000000 :
                               banked_cart_tag(ss_dout[63:48]) ? ss_dout : 64'd0;

ff_control ff_supervisor (
    .clk_service(clk_sys), .clk_native(clk_gba_native), .clk_exec(clk_gba_exec),
    .locked(pll_core_locked), .game_reset(reset_gba),
    .requested(fast_forward_requested), .audio_enabled(ff_audio_s),
    .video_busy(video_busy_s),
    .link_active(serial_link_active),
    .loader_busy(!loader_drained || !save_writes_idle || bios_ingress_busy),
    .export_active(save_export_active), .cart_idle(ff_cart_idle), .ewram_idle(ff_ewram_idle),
    .paused(ff_paused), .parked(ff_parked), .ss_save(ss_save), .ss_load(ss_load),
    .ss_loading(ss_loading), .ss_busy(ss_busy), .exec_save(ff_save), .exec_load(ff_load),
    .hold_reset(ff_reset_hold), .select_fast(ff_select), .mask(ff_phase_mask),
    .pause_exec(ff_pause), .inhibit_fills(ff_fill_inhibit), .mute(ff_mute),
    .wall_tick(ff_wall_tick), .elapsed(ff_elapsed)
);

savestate_cdc state_crossing (
    .clk_native(clk_gba_exec), .clk_service(clk_sys), .reset(reset_gba),
    .save_service(ff_save), .load_service(ff_load), .pause_service(ss_loading),
    .save_native(state_save_1x), .load_native(state_load_1x), .pause_native(state_pause_1x),
    .busy_native(state_busy_1x), .load_done_native(state_done_1x),
    .busy_service(ss_busy), .load_done_service(ss_load_done),
    .data_native(state_din_1x), .addr_native(state_addr_1x),
    .rnw_native(state_rnw_1x), .req_native(state_req_1x), .be_native(state_be_1x),
    .data_service(ss_din), .addr_service(ss_addr), .rnw_service(ss_rnw),
    .req_service(ss_req), .be_service(ss_be), .response_service(state_restore_data),
    .ack_service(ss_ack), .response_native(state_dout_1x), .ack_native(state_ack_1x)
);

save_state_controller state_controller (
    .clk_74a(clk_74a), .clk_sys(clk_sys), .reset(ss_reset),
    .bridge_wr(bridge_wr), .bridge_rd(bridge_rd),
    .bridge_endian_little(bridge_endian_little), .bridge_addr(bridge_addr),
    .bridge_wr_data(bridge_wr_data), .save_state_bridge_read_data(ss_bridge_rd_data),
    .savestate_load(savestate_load), .savestate_load_ack_s(savestate_load_ack),
    .savestate_load_busy_s(savestate_load_busy), .savestate_load_ok_s(savestate_load_ok),
    .savestate_load_err_s(savestate_load_err), .savestate_start(savestate_start),
    .savestate_start_ack_s(savestate_start_ack), .savestate_start_busy_s(savestate_start_busy),
    .savestate_start_ok_s(savestate_start_ok), .savestate_start_err_s(savestate_start_err),
    .ss_save(ss_save), .ss_load(ss_load), .ss_din(state_capture_data), .ss_dout(ss_dout),
    .ss_addr(ss_addr), .ss_rnw(ss_rnw), .ss_req(ss_req), .ss_be(ss_be), .ss_ack(ss_ack),
    .ss_busy(state_engine_busy), .load_done(ss_load_done),
    .sdram_wr_req(ss_sdram_wr_req), .sdram_wr_addr(ss_sdram_wr_addr),
    .sdram_wr_data(ss_sdram_wr_data), .sdram_wr_pending(state_wr_blocked),
    .ss_write_reserve(ss_write_reserve),
    .sdram_rd_req(ss_sdram_rd_req), .sdram_rd_addr(ss_sdram_rd_addr),
    .sdram_rd_data(sdram_rd_data), .sdram_rd_data_second(sdram_rd_data_second),
    .sdram_rd_ready(ss_sdram_rd_ready),
    .ss_serving_active(), .ss_loading(ss_loading)
);

gba_pocket_split #(
    .Softmap_GBA_Gamerom_ADDR ( 524288 ),
    .Softmap_GBA_FLASH_ADDR   ( 0 ),
    .Softmap_GBA_EEPROM_ADDR  ( 0 ),
    .rtc_enable               ( GBA_RTC_ENABLE ),
    .link_enable              ( GBA_LINK_ENABLE ),
    .turbosound               ( 1'b1 )
) gba (
    .clk1x                ( clk_gba_exec ),
    .clk6x                ( clk_gba_6x ),
    .reset                ( reset_gba ),

    .GBA_on               ( ~reset_gba ),
    .GBA_lockspeed        ( 1'b1 ),
    .ff_select            ( ff_select ),
    .ff_phase_mask        ( ff_phase_mask ),
    .ff_fill_inhibit      ( ff_fill_inhibit ),
    .ff_pause             ( ff_pause ),
    .ff_paused            ( ff_paused ),
    .ff_parked            ( ff_parked ),
    .ff_cart_idle         ( ff_cart_idle ),
    .ff_wall_tick         ( ff_wall_tick ),
    .ff_elapsed           ( ff_elapsed ),
    .GBA_cputurbo         ( 1'b0 ),
    .GBA_flash_1m         ( det_flash_1m_1x ),
    .MaxPakAddr           ( max_rom_addr_1x ),
    .SramFlashEnable      ( ~quirk_sram_1x ),
    .SaveDataLoaded       ( save_data_loaded_1x ),
    .save_initializing    ( ~boot_ready ),
    .save_boot_cache_valid( save_boot_cache_valid ),
    .save_boot_cache_data ( save_boot_cache_data ),
    .slot_live            ( slot_live ),
    .slot_loaded          ( slot_loaded ),
    .slot_req             ( slot_req ),
    .slot_addr            ( slot_addr ),
    .slot_rnw             ( slot_rnw ),
    .slot_32              ( slot_32 ),
    .slot_wdata           ( slot_wdata ),
    .slot_dma3            ( slot_dma3 ),
    .slot_done            ( slot_done ),
    .slot_rdata           ( slot_rdata ),
    .sensor_gpio          ( edb_gpio_fwd_s ),
    .sensor_window        ( edb_window_s ),
    .sensor_req           ( edb_req_s ),
    .sensor_rnw           ( edb_rnw_s ),
    .sensor_addr          ( edb_addr_s ),
    .sensor_wdata         ( edb_wdata_s ),
    .sensor_done          ( edb_done_s ),
    .sensor_rdata         ( edb_rdata_s ),
    .tilt_enable          ( quirk_tilt_1x & GBA_SENSOR_BUILD ),
    .tilt_x               ( edb_tilt_valid_s ? edb_tilt_x_s : 12'h3A0 ),
    .tilt_y               ( edb_tilt_valid_s ? edb_tilt_y_s : 12'h3A0 ),
    .memory_remap         ( quirk_memory_remap_1x ),
    .specialmodule        ( quirk_gpio_1x ),
    .shade_mode           ( color_mode_s ),
    .rumble               ( cart_rumble ),

    .RTC_title_reset      ( ~boot_ready_1x ),
    .RTC_timestampNew     ( rtc_new_1x ),
    .RTC_timestampIn      ( rtc_epoch_1x ),
    .RTC_timestampSaved   ( rtc_loaded_1x[73:42] ),
    .RTC_savedtimeIn      ( rtc_loaded_1x[41:0] ),
    .RTC_saveLoaded       ( rtc_save_loaded_1x ),
    .RTC_timestampOut     ( rtc_timestamp_out ),
    .RTC_savedtimeOut     ( rtc_savedtime_out ),
    .RTC_inuse            ( rtc_inuse_1x ),

    .bios_wraddr          ( bios_32_addr ),
    .bios_wrdata          ( bios_32_data ),
    .bios_wr              ( bios_32_wr ),

    .serial_so_out         ( serial_so_out ),
    .serial_so_oe          ( serial_so_oe ),
    .serial_so_in          ( serial_so_in ),
    .serial_si_out         ( serial_si_out ),
    .serial_si_oe          ( serial_si_oe ),
    .serial_si_in          ( serial_si_in ),
    .serial_sd_out         ( serial_sd_out ),
    .serial_sd_oe          ( serial_sd_oe ),
    .serial_sd_in          ( serial_sd_in ),
    .serial_sc_out         ( serial_sc_out ),
    .serial_sc_oe          ( serial_sc_oe ),
    .serial_sc_in          ( serial_sc_in ),
    .serial_link_active    ( serial_link_active ),
    .KeyA                 ( key_a ),
    .KeyB                 ( key_b ),
    .KeySelect            ( key_select ),
    .KeyStart             ( key_start ),
    .KeyRight             ( key_right ),
    .KeyLeft              ( key_left ),
    .KeyUp                ( key_up ),
    .KeyDown              ( key_down ),
    .KeyR                 ( key_r ),
    .KeyL                 ( key_l ),

    .sdram_Din            ( gba_cart_sdram_din ),
    .sdram_Adr            ( gba_cart_sdram_addr ),
    .sdram_rnw            ( gba_cart_sdram_rnw ),
    .sdram_ena            ( gba_cart_sdram_ena ),
    .sdram_cancel         ( gba_cart_sdram_cancel ),
    .sdram_refresh        ( gba_cart_sdram_refresh ),
    .sdram_Dout           ( gba_cart_sdram_dout ),
    .sdram_done16         ( gba_cart_sdram_done16 ),
    .sdram_done32         ( gba_cart_sdram_done32 ),

    .ewram_ena            ( ewram_ena_1x ),
    .ewram_rnw            ( ewram_rnw_1x ),
    .ewram_addr           ( ewram_addr_1x ),
    .ewram_din            ( ewram_din_1x ),
    .ewram_be             ( ewram_be_1x ),
    .ewram_dout           ( ewram_dout_1x ),
    .ewram_done           ( ewram_done_1x ),
    .ewram_read_urgent    ( ewram_read_urgent ),

    .save_eeprom          ( ),
    .save_sram            ( ),
    .save_flash           ( ),
    .load_done            ( state_done_1x ),
    .state_save           ( state_save_1x ),
    .state_load           ( state_load_1x ),
    .state_pause          ( state_pause_1x ),
    .state_busy           ( state_busy_1x ),
    .state_din            ( state_din_1x ),
    .state_dout           ( state_dout_1x ),
    .state_addr           ( state_addr_1x ),
    .state_rnw            ( state_rnw_1x ),
    .state_req            ( state_req_1x ),
    .state_be             ( state_be_1x ),
    .state_ack            ( state_ack_1x ),
    .state_ewram_idle      ( ewram_idle ),

    .pixel_out_addr       ( pixel_out_addr ),
    .pixel_out_data       ( pixel_out_data ),
    .pixel_out_we         ( pixel_out_we ),
    .game_sleep           ( game_sleep ),

    .sound_out_left       ( sound_out_left ),
    .sound_out_right      ( sound_out_right ),

    .CyclesMissing        (),
    .CyclesVsyncSpeed     (),
    .error_cpu            (),
    .error_memRequ_timeout(),
    .error_memResp_timeout(),
    .error_refresh        (),
    .cart_reset_out       ()
);


endmodule
