//
// edgba_bridge.sv — EverDrive GBA PRO motion sensors through the Pocket cart slot
//
// Talks real GBA cartridge-bus cycles to an EverDrive GBA PRO, launches a
// small ROM from its microSD with the cart's tilt and/or gyro emulation
// enabled, then:
//   - polls the Yoshi-style tilt registers (SRAM space E008000h-E0085FFh)
//     and presents the latest X/Y sample,
//   - serves host accesses to ROM space 08000000h-080001FFh (GPIO port
//     forwarding at 80000C4h-80000C8h, raw register access for diagnostics).
//
// The launch script mirrors the host calls in krikzz/gba-pro-pub
// edio/source/everdrive.c (MIT): ed_sys_rst_efu (the cart powers up in a
// boot ROM that waits for it; then wait for the reset to start and for
// menu.dat to be mapped), ed_set_cmode(CMOD_MENU), ed_dev_rst_cfg,
// ed_fifo_flush, ed_dev_stop, ed_fs_dir_make, ed_dev_set_path x3,
// ed_dev_set_cfg, ed_dev_start, ed_set_cmode(CMOD_GAME).
// The ROM it launches is /pocketsensor.gba on the EverDrive microSD.
//
// Pin map (Pocket cart_tran_*): AD[15:0] = bank2:bank3, A[23:16] = bank1
// (SRAM data D[7:0] in SRAM cycles), /CS, /RD, /WR = bank0[4..6], /CS2 = pin30.
//
// Diagnostic registers (diag = 1), ROM halfword index (byte address >> 1):
//   50h R  {state[1:0], err[3:0], 1'b0, err_pc[8:0]}
//   51h R  {tilt_valid, 3'b0, tilt_x}
//   52h R  {4'b0, tilt_y}
//   53h R  tilt sample count
//   54h R  {last status reply byte 0, byte 3}
//   55h R  {SYSSTAT sample 1, sample 2}
//   56h R  {retries[3:0], 4'b0, tilt timeouts[7:0]}
//   57h R  ED05h (version)   W command: [0] run launch script, [1] stop,
//       [2] til_en, [3] gyr_en, [4] enter run state without the script,
//       [5] forward GPIO, [6] poll tilt
//   48h RW peek address, halfword bits [15:0] (AD)
//   49h RW peek address bits [23:16] (A[23:16]); [15] 1 = SRAM space
//   4Ah RW cart ROM space at the peek address, then the address increments.
//          SRAM space: {8'h00, byte} at byte address [15:0] (/CS2), read
//          only (a write is done as a read), then the address increments
//   4Bh RW bus timing: [5:0] phase length in clocks (reset T), [8] PHI clock on
//   4Ch-4Fh R 0
//

`default_nettype none

module edgba_bridge #(
    parameter integer CLK_HZ = 74_250_000,
    parameter integer T      = 12                // bus phase in clocks (~160 ns)
) (
    input  wire        clk,

    input  wire        enable,        // own the cart slot; low resets everything
    input  wire        auto_setup,    // launch as soon as enabled, retry on errors
    input  wire        cfg_tilt,      // auto mode: til_en and tilt polling
    input  wire        cfg_gyro,      // auto mode: gyr_en and GPIO forwarding
    input  wire        diag,          // expose the diagnostic registers

    // Host access to ROM space, one request at a time. Hold host_req until
    // host_ack, then drop it for at least one clock.
    input  wire        host_req,
    input  wire        host_rnw,
    input  wire [7:0]  host_addr,     // ROM halfword index
    input  wire [15:0] host_wdata,
    output reg         host_ack = 1'b0,
    output reg  [15:0] host_rdata = 16'hFFFF,

    output wire        ready,         // launched, cart in game mode
    output reg         gave_up = 1'b0, // auto mode: retries exhausted, slot can be released
    output wire        gpio_fwd,      // host should forward its GPIO accesses
    output reg  [11:0] tilt_x = 12'h3A0,
    output reg  [11:0] tilt_y = 12'h3A0,
    output reg         tilt_valid = 1'b0,
    output reg         tilt_update = 1'b0,   // pulse with each new sample

    output reg  [15:0] ad_out = 16'h0000,
    output reg         ad_oe = 1'b1,
    input  wire [15:0] ad_in,
    output reg  [7:0]  ahi_out = 8'h00,
    output reg         ahi_oe = 1'b1,
    input  wire [7:0]  ahi_in,
    output reg         cs_n = 1'b1,
    output reg         rd_n = 1'b1,
    output reg         wr_n = 1'b1,
    output reg         cs2_n = 1'b1,
    output reg         phi = 1'b0
);

// ---------------------------------------------------------------------------
// Bus cycle engine. One access = 8 phases of T clocks (~1.3 us):
//   address -> /CS (ROM) or /CS2 (SRAM) low -> data/release -> /RD or /WR low
//   for 3T -> strobe high (read sampled) -> select high -> idle.
// ROM space: address on AD, A[23:16] = op_ahi (0 except diagnostic peeks), data on AD.
// SRAM space: byte address on AD, data on A[23:16].
// ---------------------------------------------------------------------------
localparam [1:0] OP_RRD = 2'd0, OP_RWR = 2'd1, OP_SRD = 2'd2, OP_SWR = 2'd3;

reg        op_start = 1'b0;
reg  [1:0] op_kind  = OP_RRD;
reg [15:0] op_addr  = 16'h0000;
reg  [7:0] op_ahi   = 8'h00;     // ROM A[23:16]
reg [15:0] op_wdata = 16'h0000;
reg        op_done  = 1'b0;
reg [15:0] op_rdata = 16'h0000;

reg        op_busy  = 1'b0;
reg  [2:0] op_step  = 3'd0;
reg  [7:0] op_tmr   = 8'd0;

// Phase length, adjustable from the diagnostic registers. /RD and /WR stay
// low for three phases.
reg  [5:0] tph  = T;
reg  [7:0] tph3 = 3 * T;
reg        phi_en = 1'b0;
reg  [3:0] phi_cnt = 4'd0;
always @(posedge clk) begin
    tph3 <= {2'b00, tph} + {1'b0, tph, 1'b0};
    // PHI ~4.1 MHz when enabled (74.25 MHz / 18), low otherwise as on a GBA
    if (!phi_en) begin
        phi     <= 1'b0;
        phi_cnt <= 4'd0;
    end else if (phi_cnt == 4'd8) begin
        phi     <= ~phi;
        phi_cnt <= 4'd0;
    end else begin
        phi_cnt <= phi_cnt + 4'd1;
    end
end

wire op_sram = op_kind[1];
wire op_wr   = op_kind[0];

always @(posedge clk) begin
    op_done <= 1'b0;

    if (!op_busy) begin
        cs_n  <= 1'b1;
        cs2_n <= 1'b1;
        rd_n  <= 1'b1;
        wr_n  <= 1'b1;
        if (op_start) begin
            op_busy <= 1'b1;
            op_step <= 3'd0;
            op_tmr  <= {2'b00, tph} - 8'd1;
            ad_out  <= op_addr;
            ad_oe   <= 1'b1;
            ahi_out <= op_sram ? op_wdata[7:0] : op_ahi;
            ahi_oe  <= ~(op_sram & ~op_wr);
        end
    end else if (op_tmr != 0) begin
        op_tmr <= op_tmr - 8'd1;
    end else begin
        op_step <= op_step + 3'd1;
        op_tmr  <= {2'b00, tph} - 8'd1;
        case (op_step)
        3'd0: begin
            if (op_sram) cs2_n <= 1'b0;
            else         cs_n  <= 1'b0;           // cart latches the address
        end
        3'd1: begin
            if (!op_sram) begin
                if (op_wr) ad_out <= op_wdata;
                else       ad_oe  <= 1'b0;        // cart drives AD while /RD low
            end
        end
        3'd2: begin
            if (op_wr) wr_n <= 1'b0;
            else       rd_n <= 1'b0;
            op_tmr <= tph3 - 8'd1;
        end
        3'd3: begin
            op_rdata <= op_sram ? {8'h00, ahi_in} : ad_in;
            rd_n <= 1'b1;
            wr_n <= 1'b1;                         // cart latches write data
        end
        3'd4: begin
            cs_n  <= 1'b1;
            cs2_n <= 1'b1;
        end
        default: begin
            ad_oe   <= 1'b1;
            ahi_oe  <= 1'b1;
            op_busy <= 1'b0;
            op_done <= 1'b1;
        end
        endcase
    end
end

// ---------------------------------------------------------------------------
// Launch script
// ---------------------------------------------------------------------------
localparam [7:0] SC_END = 8'h00, SC_WAITSIG = 8'h01, SC_CMODE = 8'h02,
                 SC_TX = 8'h03, SC_TXTIL = 8'h04, SC_TXGYR = 8'h05,
                 SC_ZEROS = 8'h06, SC_FLUSH = 8'h07, SC_RXSTAT = 8'h08,
                 SC_RXSTATANY = 8'h09, SC_TITLE = 8'h0A;

// Script table in block RAM; addresses past the end read SC_END.
(* ramstyle = "M10K" *) reg [7:0] script_mem [0:511];
integer si;
initial begin
    for (si = 0; si < 512; si = si + 1) script_mem[si] = SC_END;
    // BEGIN GENERATED (tools/edgba-sim/gen_script.py)
    // TX: ed_sys_rst_efu (CMD_RST_EFU, ack byte)
    script_mem[0] = 8'h03; script_mem[1] = 8'h05; script_mem[2] = 8'h2B; script_mem[3] = 8'hD4; script_mem[4] = 8'h25; script_mem[5] = 8'hDA;
    script_mem[6] = 8'h00;
    // TITLE: wait for the reset to start (<= 256 ms)
    script_mem[7] = 8'h0A; script_mem[8] = 8'h04;
    // TITLE: wait for menu.dat (<= 5 s)
    script_mem[9] = 8'h0A; script_mem[10] = 8'hCF;
    // WAITSIG: wait for SYSSTAT signature, writing CMOD_MENU each try
    script_mem[11] = 8'h01;
    // CMODE: ed_set_cmode(CMOD_MENU)
    script_mem[12] = 8'h02; script_mem[13] = 8'hAD;
    // TX: ed_dev_rst_cfg
    script_mem[14] = 8'h03; script_mem[15] = 8'h05; script_mem[16] = 8'h2B; script_mem[17] = 8'hD4; script_mem[18] = 8'h86; script_mem[19] = 8'h79;
    script_mem[20] = 8'h10;
    // FLUSH: ed_fifo_flush
    script_mem[21] = 8'h07;
    // TX: ed_check_status
    script_mem[22] = 8'h03; script_mem[23] = 8'h04; script_mem[24] = 8'h2B; script_mem[25] = 8'hD4; script_mem[26] = 8'h10; script_mem[27] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[28] = 8'h08;
    // TX: ed_dev_stop
    script_mem[29] = 8'h03; script_mem[30] = 8'h05; script_mem[31] = 8'h2B; script_mem[32] = 8'hD4; script_mem[33] = 8'h86; script_mem[34] = 8'h79;
    script_mem[35] = 8'h11;
    // TX: ed_check_status
    script_mem[36] = 8'h03; script_mem[37] = 8'h04; script_mem[38] = 8'h2B; script_mem[39] = 8'hD4; script_mem[40] = 8'h10; script_mem[41] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[42] = 8'h08;
    // TX: ed_fs_dir_make (may already exist)
    script_mem[43] = 8'h03; script_mem[44] = 8'h25; script_mem[45] = 8'h2B; script_mem[46] = 8'hD4; script_mem[47] = 8'hD2; script_mem[48] = 8'h2D;
    script_mem[49] = 8'h1F; script_mem[50] = 8'h00; script_mem[51] = 8'h65; script_mem[52] = 8'h64; script_mem[53] = 8'h67; script_mem[54] = 8'h62;
    script_mem[55] = 8'h61; script_mem[56] = 8'h2F; script_mem[57] = 8'h67; script_mem[58] = 8'h61; script_mem[59] = 8'h6D; script_mem[60] = 8'h65;
    script_mem[61] = 8'h64; script_mem[62] = 8'h61; script_mem[63] = 8'h74; script_mem[64] = 8'h61; script_mem[65] = 8'h2F; script_mem[66] = 8'h70;
    script_mem[67] = 8'h6F; script_mem[68] = 8'h63; script_mem[69] = 8'h6B; script_mem[70] = 8'h65; script_mem[71] = 8'h74; script_mem[72] = 8'h73;
    script_mem[73] = 8'h65; script_mem[74] = 8'h6E; script_mem[75] = 8'h73; script_mem[76] = 8'h6F; script_mem[77] = 8'h72; script_mem[78] = 8'h2E;
    script_mem[79] = 8'h67; script_mem[80] = 8'h62; script_mem[81] = 8'h61;
    // TX: ed_check_status
    script_mem[82] = 8'h03; script_mem[83] = 8'h04; script_mem[84] = 8'h2B; script_mem[85] = 8'hD4; script_mem[86] = 8'h10; script_mem[87] = 8'hEF;
    // RXSTATANY: ed_check_status (reply)
    script_mem[88] = 8'h09;
    // TX: ed_dev_set_path(DEV_PATH_ROM)
    script_mem[89] = 8'h03; script_mem[90] = 8'h18; script_mem[91] = 8'h2B; script_mem[92] = 8'hD4; script_mem[93] = 8'h86; script_mem[94] = 8'h79;
    script_mem[95] = 8'h21; script_mem[96] = 8'h00; script_mem[97] = 8'h10; script_mem[98] = 8'h00; script_mem[99] = 8'h70; script_mem[100] = 8'h6F;
    script_mem[101] = 8'h63; script_mem[102] = 8'h6B; script_mem[103] = 8'h65; script_mem[104] = 8'h74; script_mem[105] = 8'h73; script_mem[106] = 8'h65;
    script_mem[107] = 8'h6E; script_mem[108] = 8'h73; script_mem[109] = 8'h6F; script_mem[110] = 8'h72; script_mem[111] = 8'h2E; script_mem[112] = 8'h67;
    script_mem[113] = 8'h62; script_mem[114] = 8'h61;
    // TX: ed_check_status
    script_mem[115] = 8'h03; script_mem[116] = 8'h04; script_mem[117] = 8'h2B; script_mem[118] = 8'hD4; script_mem[119] = 8'h10; script_mem[120] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[121] = 8'h08;
    // TX: ed_dev_set_path(DEV_PATH_BRM)
    script_mem[122] = 8'h03; script_mem[123] = 8'h30; script_mem[124] = 8'h2B; script_mem[125] = 8'hD4; script_mem[126] = 8'h86; script_mem[127] = 8'h79;
    script_mem[128] = 8'h21; script_mem[129] = 8'h01; script_mem[130] = 8'h28; script_mem[131] = 8'h00; script_mem[132] = 8'h65; script_mem[133] = 8'h64;
    script_mem[134] = 8'h67; script_mem[135] = 8'h62; script_mem[136] = 8'h61; script_mem[137] = 8'h2F; script_mem[138] = 8'h67; script_mem[139] = 8'h61;
    script_mem[140] = 8'h6D; script_mem[141] = 8'h65; script_mem[142] = 8'h64; script_mem[143] = 8'h61; script_mem[144] = 8'h74; script_mem[145] = 8'h61;
    script_mem[146] = 8'h2F; script_mem[147] = 8'h70; script_mem[148] = 8'h6F; script_mem[149] = 8'h63; script_mem[150] = 8'h6B; script_mem[151] = 8'h65;
    script_mem[152] = 8'h74; script_mem[153] = 8'h73; script_mem[154] = 8'h65; script_mem[155] = 8'h6E; script_mem[156] = 8'h73; script_mem[157] = 8'h6F;
    script_mem[158] = 8'h72; script_mem[159] = 8'h2E; script_mem[160] = 8'h67; script_mem[161] = 8'h62; script_mem[162] = 8'h61; script_mem[163] = 8'h2F;
    script_mem[164] = 8'h62; script_mem[165] = 8'h72; script_mem[166] = 8'h61; script_mem[167] = 8'h6D; script_mem[168] = 8'h2E; script_mem[169] = 8'h73;
    script_mem[170] = 8'h72; script_mem[171] = 8'h6D;
    // TX: ed_check_status
    script_mem[172] = 8'h03; script_mem[173] = 8'h04; script_mem[174] = 8'h2B; script_mem[175] = 8'hD4; script_mem[176] = 8'h10; script_mem[177] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[178] = 8'h08;
    // TX: ed_dev_set_path(DEV_PATH_RTC)
    script_mem[179] = 8'h03; script_mem[180] = 8'h32; script_mem[181] = 8'h2B; script_mem[182] = 8'hD4; script_mem[183] = 8'h86; script_mem[184] = 8'h79;
    script_mem[185] = 8'h21; script_mem[186] = 8'h02; script_mem[187] = 8'h2A; script_mem[188] = 8'h00; script_mem[189] = 8'h65; script_mem[190] = 8'h64;
    script_mem[191] = 8'h67; script_mem[192] = 8'h62; script_mem[193] = 8'h61; script_mem[194] = 8'h2F; script_mem[195] = 8'h67; script_mem[196] = 8'h61;
    script_mem[197] = 8'h6D; script_mem[198] = 8'h65; script_mem[199] = 8'h64; script_mem[200] = 8'h61; script_mem[201] = 8'h74; script_mem[202] = 8'h61;
    script_mem[203] = 8'h2F; script_mem[204] = 8'h70; script_mem[205] = 8'h6F; script_mem[206] = 8'h63; script_mem[207] = 8'h6B; script_mem[208] = 8'h65;
    script_mem[209] = 8'h74; script_mem[210] = 8'h73; script_mem[211] = 8'h65; script_mem[212] = 8'h6E; script_mem[213] = 8'h73; script_mem[214] = 8'h6F;
    script_mem[215] = 8'h72; script_mem[216] = 8'h2E; script_mem[217] = 8'h67; script_mem[218] = 8'h62; script_mem[219] = 8'h61; script_mem[220] = 8'h2F;
    script_mem[221] = 8'h74; script_mem[222] = 8'h73; script_mem[223] = 8'h74; script_mem[224] = 8'h61; script_mem[225] = 8'h6D; script_mem[226] = 8'h70;
    script_mem[227] = 8'h2E; script_mem[228] = 8'h72; script_mem[229] = 8'h74; script_mem[230] = 8'h63;
    // TX: ed_check_status
    script_mem[231] = 8'h03; script_mem[232] = 8'h04; script_mem[233] = 8'h2B; script_mem[234] = 8'hD4; script_mem[235] = 8'h10; script_mem[236] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[237] = 8'h08;
    // TX: ed_dev_set_cfg: rom_size
    script_mem[238] = 8'h03; script_mem[239] = 8'h09; script_mem[240] = 8'h2B; script_mem[241] = 8'hD4; script_mem[242] = 8'h86; script_mem[243] = 8'h79;
    script_mem[244] = 8'h20; script_mem[245] = 8'h00; script_mem[246] = 8'h00; script_mem[247] = 8'h02; script_mem[248] = 8'h00;
    // ZEROS: brm_size, rom_type, brm_type (off), rtc_en
    script_mem[249] = 8'h06; script_mem[250] = 8'h10;
    // TXTIL: til_en
    script_mem[251] = 8'h04;
    // ZEROS: til_en upper bytes
    script_mem[252] = 8'h06; script_mem[253] = 8'h03;
    // TXGYR: gyr_en
    script_mem[254] = 8'h05;
    // ZEROS: gyr_en upper bytes, sol_en
    script_mem[255] = 8'h06; script_mem[256] = 8'h07;
    // TX: sol_sens (menu default)
    script_mem[257] = 8'h03; script_mem[258] = 8'h04; script_mem[259] = 8'h02; script_mem[260] = 8'h00; script_mem[261] = 8'h00; script_mem[262] = 8'h00;
    // ZEROS: til_flip, mode_b, reserved[5]
    script_mem[263] = 8'h06; script_mem[264] = 8'h1C;
    // TX: ed_check_status
    script_mem[265] = 8'h03; script_mem[266] = 8'h04; script_mem[267] = 8'h2B; script_mem[268] = 8'hD4; script_mem[269] = 8'h10; script_mem[270] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[271] = 8'h08;
    // TX: ed_dev_start
    script_mem[272] = 8'h03; script_mem[273] = 8'h06; script_mem[274] = 8'h2B; script_mem[275] = 8'hD4; script_mem[276] = 8'h86; script_mem[277] = 8'h79;
    script_mem[278] = 8'h12; script_mem[279] = 8'h00;
    // TX: ed_check_status
    script_mem[280] = 8'h03; script_mem[281] = 8'h04; script_mem[282] = 8'h2B; script_mem[283] = 8'hD4; script_mem[284] = 8'h10; script_mem[285] = 8'hEF;
    // RXSTAT: ed_check_status (reply)
    script_mem[286] = 8'h08;
    // CMODE: ed_set_cmode(CMOD_GAME)
    script_mem[287] = 8'h02; script_mem[288] = 8'hAA;
    // END: launched
    script_mem[289] = 8'h00;
    // END GENERATED
end

// EverDrive registers, ROM halfword index
localparam [15:0] R_FIFODATA = 16'h0040, R_FIFOSTAT = 16'h0041,
                  R_SYSSTAT  = 16'h0042, R_CMODE    = 16'h0047,
                  R_TITLE    = 16'h0050;   // ROM header title, "EV" once menu.dat is mapped

localparam integer MS_DIV        = CLK_HZ / 1000;
localparam integer SIG_TRIES     = 15000;  // ~15 s of 1 ms polls
localparam integer RX_TIMEOUT_MS = 8000;
localparam integer RETRY_MS      = 2000;
localparam integer MAX_RETRIES   = 3;
localparam integer TILT_EVERY_MS = 4;
localparam integer TILT_WAIT_MS  = 2;

localparam [3:0] E_NONE = 4'd0, E_NOSIG = 4'd1, E_RXTIMEOUT = 4'd2,
                 E_STATKEY = 4'd3, E_STATUS = 4'd4, E_BADOP = 4'd5;

localparam [1:0] S_IDLE = 2'd0, S_SCRIPT = 2'd1, S_RUN = 2'd2, S_ERR = 2'd3;

// free-running millisecond clock; timeouts compare elapsed time against it
reg [16:0] ms_div = 17'd0;
reg [15:0] now_ms = 16'd0;
reg        ms_tick = 1'b0;
always @(posedge clk) begin
    ms_tick <= 1'b0;
    if (ms_div == MS_DIV - 1) begin
        ms_div  <= 17'd0;
        now_ms  <= now_ms + 16'd1;
        ms_tick <= 1'b1;
    end else begin
        ms_div <= ms_div + 17'd1;
    end
end

localparam [4:0]
    Q_FETCH    = 5'd0,  Q_OPWAIT   = 5'd1,  Q_SIG_RD1  = 5'd2,  Q_SIG_RD2  = 5'd3,
    Q_SIG_CHK  = 5'd4,  Q_SIG_WAIT = 5'd5,  Q_TXLOOP   = 5'd6,  Q_ZLOOP    = 5'd7,
    Q_FL_W2    = 5'd8,  Q_FL_POLL  = 5'd9,  Q_FL_CHK   = 5'd10, Q_RX_POLL  = 5'd11,
    Q_RX_CHK   = 5'd12, Q_RX_DATA  = 5'd13, Q_RX_DONE  = 5'd14, Q_SERVE    = 5'd15,
    Q_HOSTDONE = 5'd16, Q_T_W2     = 5'd17, Q_T_STAT   = 5'd18, Q_T_CHK    = 5'd19,
    Q_T_XL     = 5'd20, Q_T_YL     = 5'd21, Q_T_DONE   = 5'd22, Q_ERRWAIT  = 5'd23,
    Q_FETCH0   = 5'd24, Q_ARG      = 5'd25, Q_BUBBLE   = 5'd26, Q_TT_CHK   = 5'd27,
    Q_TT_WAIT  = 5'd28;

reg  [1:0] state    = S_IDLE;
reg  [4:0] q        = Q_SERVE;
reg  [4:0] q_ret    = Q_SERVE;
reg  [8:0] pc       = 9'd0;
reg  [7:0] cur_op   = SC_END;
reg  [7:0] cnt      = 8'd0;
reg  [3:0] err      = E_NONE;
reg  [8:0] err_pc   = 9'd0;
reg  [3:0] retries  = 4'd0;
reg [13:0] tries    = 14'd0;
reg  [1:0] boot_tries = 2'd0;  // extra CMD_RST_EFU sent since enable
reg [15:0] t0_ms    = 16'd0;   // start of the current timeout
reg [15:0] tilt_t0  = 16'd0;   // last tilt sample request
reg [11:0] flush_n  = 12'd0;
reg  [1:0] rx_idx   = 2'd0;
reg  [7:0] stat0 = 8'h00, stat3 = 8'h00;
reg  [7:0] sys_v1 = 8'h00, sys_v2 = 8'h00;
reg  [7:0] cmd      = 8'h00;
reg [15:0] tilt_count    = 16'd0;
reg  [7:0] tilt_timeouts = 8'd0;
reg  [7:0] tilt_xl  = 8'h00, tilt_yl = 8'h00;
reg  [3:0] tilt_xh  = 4'h0;
reg        host_hold = 1'b0;
reg        start_req = 1'b0;   // diagnostic commands, applied between bus cycles
reg        run_req   = 1'b0;
reg        abort     = 1'b0;
reg        enable_r  = 1'b0;

wire eff_til  = diag ? cmd[2] : cfg_tilt;
wire eff_gyr  = diag ? cmd[3] : cfg_gyro;
wire eff_fwd  = diag ? cmd[5] : cfg_gyro;
wire eff_poll = diag ? cmd[6] : cfg_tilt;

assign ready    = enable & (state == S_RUN);
assign gpio_fwd = ready & eff_fwd;
always @(posedge clk) gave_up <= enable & auto_setup & (state == S_ERR) & (retries == MAX_RETRIES);

// Script byte at pc, one clock late (block RAM). Every jump into Q_FETCH
// passes through Q_FETCH0 so sb has caught up with pc.
reg [7:0] sb = SC_END;
always @(posedge clk) sb <= script_mem[pc];
wire [15:0] elapsed_ms = now_ms - t0_ms;

wire host_new   = host_req & ~host_hold & ~host_ack;
wire host_peek  = diag & (host_addr == 8'h4A);
wire host_local = diag & ((host_addr[7:3] == 5'b0101_0) |                // 50h-57h
                          (host_addr[7:3] == 5'b0100_1 & ~host_peek));   // 48h-4Fh

reg [15:0] peek_lo = 16'h0000;
reg  [7:0] peek_hi = 8'h00;
reg        peek_sram = 1'b0;   // peeks go to SRAM space
reg        peek_op = 1'b0;     // the bus access in flight is a peek

reg [15:0] local_rd;
always @* begin
    case ({host_addr[4], host_addr[2:0]})
    4'h8: local_rd = {state, err, 1'b0, err_pc};
    4'h9: local_rd = {tilt_valid, 3'b000, tilt_x};
    4'hA: local_rd = {4'h0, tilt_y};
    4'hB: local_rd = tilt_count;
    4'hC: local_rd = {stat0, stat3};
    4'hD: local_rd = {sys_v1, sys_v2};
    4'hE: local_rd = {retries, 4'h0, tilt_timeouts};
    4'hF: local_rd = 16'hED05;
    4'h0: local_rd = peek_lo;
    4'h1: local_rd = {peek_sram, 7'd0, peek_hi};
    4'h3: local_rd = {7'd0, phi_en, 2'b00, tph};
    default: local_rd = 16'h0000;
    endcase
end

task automatic bus(input [1:0] kind, input [15:0] addr, input [15:0] wdata, input [4:0] ret);
    begin
        op_kind  <= kind;
        op_addr  <= addr;
        op_wdata <= wdata;
        op_ahi   <= 8'h00;
        op_start <= 1'b1;
        q_ret    <= ret;
        q        <= Q_OPWAIT;
    end
endtask

// err_pc is the script address just past the failing opcode
task automatic fail(input [3:0] code);
    begin
        err     <= code;
        err_pc  <= pc;
        state   <= S_ERR;
        t0_ms   <= now_ms;
        q       <= Q_ERRWAIT;
    end
endtask

// Raw host access; a peek goes to the peek address instead of the window.
task automatic host_bus;
    begin
        bus((host_peek & peek_sram) ? OP_SRD : host_rnw ? OP_RRD : OP_RWR,
            host_peek ? peek_lo : {8'h00, host_addr}, host_wdata, Q_HOSTDONE);
        if (host_peek) op_ahi <= peek_hi;
        peek_op <= host_peek;
    end
endtask

task automatic start_script;
    begin
        state   <= S_SCRIPT;
        pc      <= 9'd0;
        err     <= E_NONE;
        q       <= Q_FETCH0;
    end
endtask

always @(posedge clk) begin
    op_start    <= 1'b0;
    host_ack    <= 1'b0;
    tilt_update <= 1'b0;
    enable_r    <= enable;

    if (host_ack)  host_hold <= 1'b1;
    if (!host_req) host_hold <= 1'b0;

    if (!enable) begin
        // Not our slot: answer any stray host access so the CPU never hangs.
        state      <= S_IDLE;
        q          <= Q_SERVE;
        cmd        <= 8'h00;
        start_req  <= 1'b0;
        run_req    <= 1'b0;
        abort      <= 1'b0;
        retries    <= 4'd0;
        boot_tries <= 2'd0;
        tilt_valid <= 1'b0;
        tilt_count <= 16'd0;
        tilt_timeouts <= 8'd0;
        tilt_x     <= 12'h3A0;
        tilt_y     <= 12'h3A0;
        tph        <= T;
        phi_en     <= 1'b0;
        if (host_new) begin
            host_rdata <= 16'hFFFF;
            host_ack   <= 1'b1;
        end
    end else begin
        if (enable && !enable_r && auto_setup) begin
            start_script;
        end else begin

        // Local registers answer immediately in every state.
        if (host_new && host_local && q != Q_HOSTDONE) begin
            host_rdata <= local_rd;
            host_ack   <= 1'b1;
            if (!host_rnw && host_addr == 8'h48) peek_lo <= host_wdata;
            if (!host_rnw && host_addr == 8'h49) begin
                peek_hi   <= host_wdata[7:0];
                peek_sram <= host_wdata[15];
            end
            if (!host_rnw && host_addr == 8'h4B) begin
                tph    <= (host_wdata[5:0] == 6'd0) ? 6'd1 : host_wdata[5:0];
                phi_en <= host_wdata[8];
            end
            if (!host_rnw && host_addr == 8'h57) begin
                cmd       <= host_wdata[7:0];
                abort     <= host_wdata[1];
                start_req <= host_wdata[0] & ~host_wdata[1];
                run_req   <= host_wdata[4] & ~host_wdata[1] & ~host_wdata[0];
            end
        end else if (host_new && state == S_SCRIPT) begin
            // The cart is mid-command: raw accesses are refused.
            host_rdata <= 16'hFFFF;
            host_ack   <= 1'b1;
        end

        if (abort && q != Q_OPWAIT) begin
            abort <= 1'b0;
            state <= S_IDLE;
            q     <= Q_SERVE;
        end else case (q)
        Q_OPWAIT: if (op_done) q <= q_ret;

        // ---------------- script interpreter ----------------
        Q_FETCH0: q <= Q_FETCH;
        Q_BUBBLE: q <= q_ret;

        Q_FETCH: begin
            pc     <= pc + 9'd1;
            cur_op <= sb;
            case (sb)
            SC_END: begin
                state     <= S_RUN;
                retries   <= 4'd0;
                boot_tries <= 2'd0;
                tilt_t0   <= now_ms;
                q         <= Q_SERVE;
            end
            SC_WAITSIG: begin
                tries <= 14'd0;
                bus(OP_RWR, R_CMODE, 16'h00AD, Q_SIG_RD1);
            end
            SC_CMODE, SC_TX, SC_ZEROS, SC_TITLE: begin
                q     <= Q_BUBBLE;            // wait for the operand byte
                q_ret <= Q_ARG;
            end
            SC_TXTIL: bus(OP_RWR, R_FIFODATA, {15'd0, eff_til}, Q_FETCH0);
            SC_TXGYR: bus(OP_RWR, R_FIFODATA, {15'd0, eff_gyr}, Q_FETCH0);
            SC_FLUSH: bus(OP_RWR, R_FIFODATA, 16'h0000, Q_FL_W2);
            SC_RXSTAT, SC_RXSTATANY: begin
                rx_idx  <= 2'd0;
                t0_ms   <= now_ms;
                q       <= Q_RX_POLL;
            end
            default: fail(E_BADOP);
            endcase
        end

        Q_ARG: begin
            pc <= pc + 9'd1;
            case (cur_op)
            SC_CMODE: bus(OP_RWR, R_CMODE, {8'h00, sb}, Q_FETCH0);
            SC_TX: begin
                cnt   <= sb;
                q     <= Q_BUBBLE;            // wait for the first data byte
                q_ret <= Q_TXLOOP;
            end
            SC_TITLE: begin
                cnt   <= sb;
                tries <= 14'd0;
                bus(OP_RRD, R_TITLE, 16'h0000, Q_TT_CHK);
            end
            default: begin
                cnt <= sb;
                q   <= Q_ZLOOP;
            end
            endcase
        end

        // TITLE: wait until the title does (arg[7] = 1) or does not (0) read
        // "EV", polling every ms; after arg[6:0] * 64 ms carry on regardless.
        // CMD_RST_EFU is lost while the cart powers up, and in game mode (locked
        // registers). So while waiting for "EV" (normally there in ~0.6 s),
        // unlock and restart the script every 2 s, up to three times, before
        // the full wait.
        Q_TT_CHK: begin
            if ((op_rdata == 16'h5645) == cnt[7] || tries[12:6] == cnt[6:0]) begin
                q <= Q_FETCH0;
            end else if (cnt[7] && boot_tries != 2'd3 && tries[12:6] == 7'd32) begin
                boot_tries <= boot_tries + 2'd1;
                pc         <= 9'd0;
                bus(OP_RWR, R_CMODE, 16'h00AD, Q_FETCH0);
            end else begin
                tries <= tries + 14'd1;
                q     <= Q_TT_WAIT;
            end
        end
        Q_TT_WAIT: if (ms_tick) bus(OP_RRD, R_TITLE, 16'h0000, Q_TT_CHK);

        Q_SIG_RD1: bus(OP_RRD, R_SYSSTAT, 16'h0000, Q_SIG_RD2);
        Q_SIG_RD2: begin
            sys_v1 <= op_rdata[7:0];
            bus(OP_RRD, R_SYSSTAT, 16'h0000, Q_SIG_CHK);
        end
        Q_SIG_CHK: begin
            sys_v2 <= op_rdata[7:0];
            if (sys_v1[7:4] == 4'hA && op_rdata[7:4] == 4'hA && sys_v1[3] != op_rdata[3]) begin
                q <= Q_FETCH0;
            end else if (tries == SIG_TRIES - 1) begin
                fail(E_NOSIG);
            end else begin
                tries <= tries + 14'd1;
                q     <= Q_SIG_WAIT;
            end
        end
        Q_SIG_WAIT: if (ms_tick) bus(OP_RWR, R_CMODE, 16'h00AD, Q_SIG_RD1);   // ~1 ms between tries

        Q_TXLOOP: begin
            if (cnt == 8'd0) begin
                q <= Q_FETCH0;
            end else begin
                cnt <= cnt - 8'd1;
                pc  <= pc + 9'd1;
                bus(OP_RWR, R_FIFODATA, {8'h00, sb}, Q_TXLOOP);
            end
        end
        Q_ZLOOP: begin
            if (cnt == 8'd0) begin
                q <= Q_FETCH0;
            end else begin
                cnt <= cnt - 8'd1;
                bus(OP_RWR, R_FIFODATA, 16'h0000, Q_ZLOOP);
            end
        end

        // ed_fifo_flush: two zero writes, then drain while data is waiting
        Q_FL_W2: begin
            flush_n <= 12'd0;
            bus(OP_RWR, R_FIFODATA, 16'h0000, Q_FL_POLL);
        end
        Q_FL_POLL: bus(OP_RRD, R_FIFOSTAT, 16'h0000, Q_FL_CHK);
        Q_FL_CHK: begin
            if (op_rdata[7] || flush_n == 12'd2047) begin
                q <= Q_FETCH0;
            end else begin
                flush_n <= flush_n + 12'd1;
                bus(OP_RRD, R_FIFODATA, 16'h0000, Q_FL_POLL);
            end
        end

        // four-byte status reply: 5Ah, x, x, status
        Q_RX_POLL: bus(OP_RRD, R_FIFOSTAT, 16'h0000, Q_RX_CHK);
        Q_RX_CHK: begin
            if (!op_rdata[7]) begin
                bus(OP_RRD, R_FIFODATA, 16'h0000, Q_RX_DATA);
            end else if (elapsed_ms >= RX_TIMEOUT_MS) begin
                fail(E_RXTIMEOUT);
            end else begin
                q <= Q_RX_POLL;
            end
        end
        Q_RX_DATA: begin
            if (rx_idx == 2'd0) stat0 <= op_rdata[7:0];
            if (rx_idx == 2'd3) stat3 <= op_rdata[7:0];
            rx_idx  <= rx_idx + 2'd1;
            t0_ms   <= now_ms;
            q       <= (rx_idx == 2'd3) ? Q_RX_DONE : Q_RX_POLL;
        end
        Q_RX_DONE: begin
            if (cur_op == SC_RXSTATANY) begin
                q <= Q_FETCH0;
            end else if (stat0 != 8'h5A) begin
                fail(E_STATKEY);
            end else if (stat3 != 8'h00) begin
                fail(E_STATUS);
            end else begin
                q <= Q_FETCH0;
            end
        end

        // ---------------- idle / run: host accesses and tilt polling ----------------
        Q_SERVE: begin
            if (start_req) begin
                start_req <= 1'b0;
                retries   <= 4'd0;
                start_script;
            end else if (run_req) begin
                run_req <= 1'b0;
                state   <= S_RUN;
                tilt_t0 <= now_ms;
            end else if (host_new && !host_local) begin
                host_bus;
            end else if (state == S_RUN && eff_poll && (now_ms - tilt_t0) >= TILT_EVERY_MS) begin
                tilt_t0 <= now_ms;
                bus(OP_SWR, 16'h8000, 16'h0055, Q_T_W2);
            end
        end
        Q_HOSTDONE: begin
            host_rdata <= op_rdata;
            host_ack   <= 1'b1;
            if (peek_op) {peek_hi, peek_lo} <= {peek_hi, peek_lo} + 24'd1;
            q          <= (state == S_ERR) ? Q_ERRWAIT : Q_SERVE;
        end

        // Yoshi tilt: 55h -> E008000h, AAh -> E008100h, wait for E008300h bit 7,
        // then X = E008300h[3:0]:E008200h, Y = E008500h[3:0]:E008400h
        Q_T_W2: begin
            t0_ms <= now_ms;
            bus(OP_SWR, 16'h8100, 16'h00AA, Q_T_STAT);
        end
        Q_T_STAT: bus(OP_SRD, 16'h8300, 16'h0000, Q_T_CHK);
        Q_T_CHK: begin
            if (op_rdata[7]) begin
                tilt_xh <= op_rdata[3:0];
                bus(OP_SRD, 16'h8200, 16'h0000, Q_T_XL);
            end else if (elapsed_ms >= TILT_WAIT_MS) begin
                tilt_timeouts <= tilt_timeouts + 8'd1;
                q <= Q_SERVE;
            end else begin
                q <= Q_T_STAT;
            end
        end
        Q_T_XL: begin
            tilt_xl <= op_rdata[7:0];
            bus(OP_SRD, 16'h8400, 16'h0000, Q_T_YL);
        end
        Q_T_YL: begin
            tilt_yl <= op_rdata[7:0];
            bus(OP_SRD, 16'h8500, 16'h0000, Q_T_DONE);
        end
        Q_T_DONE: begin
            tilt_x      <= {tilt_xh, tilt_xl};
            tilt_y      <= {op_rdata[3:0], tilt_yl};
            tilt_valid  <= 1'b1;
            tilt_update <= 1'b1;
            tilt_count  <= tilt_count + 16'd1;
            q           <= Q_SERVE;
        end

        // ---------------- error: optional automatic retry ----------------
        Q_ERRWAIT: begin
            if (host_new && !host_local) begin
                host_bus;
            end else if (auto_setup && retries != MAX_RETRIES) begin
                if (elapsed_ms >= RETRY_MS) begin
                    retries <= retries + 4'd1;
                    start_script;
                end
            end else begin
                q <= Q_SERVE;
            end
        end

        default: q <= Q_SERVE;
        endcase
        end
    end
end

endmodule

// ---------------------------------------------------------------------------
// Host channel crossing: one request at a time from the core clock to the
// bridge clock. The core waits for sys_done after each sys_req. If it issues
// a new request before the old one finishes (it was reset mid-access), the
// stale reply is dropped and the new request is sent.
// ---------------------------------------------------------------------------
module edgba_host_cdc (
    input  wire        clk_sys,
    input  wire        sys_req,          // pulse, fields valid with it
    input  wire        sys_rnw,
    input  wire [7:0]  sys_addr,
    input  wire [15:0] sys_wdata,
    output reg         sys_done = 1'b0,  // pulse
    output reg  [15:0] sys_rdata = 16'hFFFF,

    input  wire        clk_br,
    output reg         host_req = 1'b0,
    output reg         host_rnw = 1'b1,
    output reg  [7:0]  host_addr = 8'h00,
    output reg  [15:0] host_wdata = 16'h0000,
    input  wire        host_ack,
    input  wire [15:0] host_rdata
);

reg        req_t = 1'b0, ack_t = 1'b0;
reg        inflight = 1'b0, pending = 1'b0;
reg        rnw_r = 1'b1;
reg  [7:0] addr_r = 8'h00;
reg [15:0] wdata_r = 16'h0000;
reg [15:0] rdata_br = 16'hFFFF;
reg  [2:0] ack_s = 3'b000;
reg  [2:0] req_s = 3'b000;

wire ack_edge = ack_s[2] ^ ack_s[1];

always @(posedge clk_sys) begin
    sys_done <= 1'b0;
    ack_s    <= {ack_s[1:0], ack_t};

    if (sys_req) begin
        rnw_r   <= sys_rnw;
        addr_r  <= sys_addr;
        wdata_r <= sys_wdata;
    end

    if (ack_edge) begin
        if (pending || sys_req) begin
            pending <= 1'b0;
            req_t   <= ~req_t;
        end else begin
            inflight  <= 1'b0;
            sys_done  <= 1'b1;
            sys_rdata <= rdata_br;
        end
    end else if (sys_req) begin
        if (inflight) begin
            pending <= 1'b1;
        end else begin
            inflight <= 1'b1;
            req_t    <= ~req_t;
        end
    end
end

always @(posedge clk_br) begin
    req_s <= {req_s[1:0], req_t};
    if (req_s[2] ^ req_s[1]) begin
        host_req   <= 1'b1;
        host_rnw   <= rnw_r;
        host_addr  <= addr_r;
        host_wdata <= wdata_r;
    end
    if (host_ack) begin
        host_req <= 1'b0;
        rdata_br <= host_rdata;
        ack_t    <= ~ack_t;
    end
end

endmodule

// ---------------------------------------------------------------------------
// Tilt sample crossing. Samples arrive every few milliseconds, so a toggle
// with the held value is enough.
// ---------------------------------------------------------------------------
module edgba_tilt_cdc (
    input  wire        clk_br,
    input  wire        update,
    input  wire        valid,
    input  wire [11:0] x,
    input  wire [11:0] y,

    input  wire        clk_dst,
    output reg         valid_s = 1'b0,
    output reg  [11:0] x_s = 12'h3A0,
    output reg  [11:0] y_s = 12'h3A0
);

reg        upd_t = 1'b0;
reg [23:0] hold  = {12'h3A0, 12'h3A0};
reg  [2:0] upd_s = 3'b000;
reg  [1:0] val_s = 2'b00;

always @(posedge clk_br) begin
    if (update) begin
        hold  <= {x, y};
        upd_t <= ~upd_t;
    end
end

always @(posedge clk_dst) begin
    upd_s   <= {upd_s[1:0], upd_t};
    val_s   <= {val_s[0], valid};
    valid_s <= val_s[1];
    if (upd_s[2] ^ upd_s[1]) {x_s, y_s} <= hold;
end

endmodule

`default_nettype wire
