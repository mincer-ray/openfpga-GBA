//
// sdram_pocket.sv — SDRAM controller for Analogue Pocket
//
// Ch1: Save export and state reads (64-bit bursts), ROM/save/state writes (16-bit)
// Ch2: EWRAM 32-bit reads/writes (burst-4 read, capture first 2 words;
//       two sequential WRITEs for 32-bit write)
// Cart: MiSTer-accuracy memorymux_extern runtime channel. Address is a byte
//       softmap address; done16 pulses on the first 16-bit word and done32
//       pulses on the second word.
//
// Based on GBA_MiSTer sdram.sv (Sorgelig, GPL-3.0).
// Originally simplified to 1-channel for ROM only. Ch2 re-added to move
// EWRAM from slow PSRAM (~25 cycle latency) to fast SDRAM (~8 cycles),
// eliminating CPU cycle starvation that caused audio pitch warble.
//
// Pocket SDRAM: AS4C32M16MSA-6BIN — 512 Mbit (64 MB), 16-bit, 166 MHz max
// Configuration: CAS latency 3, burst length 4, sequential access
//
// Physical byte map (all channels share this address space):
//   Cartridge saves: 0x0000000 - 0x007FFFF (expanded byte storage)
//   ROM:             0x0080000 - 0x207FFFF (up to 32 MiB)
//   EWRAM:           0x2080000 - 0x20BFFFF (256 KiB)
//   State staging:   0x20C0000 - 0x2120D17
//
// Copyright (c) 2015-2019 Sorgelig (original 3-channel design)
// Modified 2026 for Analogue Pocket
//
// SPDX-License-Identifier: GPL-3.0-or-later
//

module sdram_pocket (
    input  wire        clk,          // ~100 MHz system clock
    input  wire        clk_sdram,    // ~100 MHz, ~248° phase — DDR-forwarded to dram_clk pin
    input  wire        reset,        // Active-high reset (active while PLL not locked)

    // Ch1: Save export and state restore
    input  wire        rd_req,       // Read request pulse
    input  wire [24:0] rd_addr,      // DWORD address
    output reg  [31:0] rd_data,      // First dword (valid when rd_ready=1)
    output reg  [31:0] rd_data_second, // Second dword (valid 1 cycle after rd_ready=1)
    output reg         rd_ready,     // Read data valid pulse

    // Ch1: ROM loading, save initialization and state staging
    input  wire        wr_req,       // Write request pulse
    input  wire [24:0] wr_addr,      // WORD address (25-bit -> 64 MB byte addressable)
    input  wire [15:0] wr_data,      // 16-bit write data

    // Ch2: The EWRAM bridge merges partial writes before issuing full words.
    input  wire        ch2_rd,       // Read request pulse
    input  wire        ch2_urgent,   // Captured foreground EWRAM read in progress
    input  wire        ch2_wr,       // Write request pulse
    input  wire [24:0] ch2_addr,     // DWORD address
    input  wire [31:0] ch2_din,      // 32-bit write data
    output reg  [31:0] ch2_dout,     // 32-bit read data (valid when ch2_ready=1)
    output reg         ch2_ready,    // Ch2 operation complete pulse

    // Runtime cart/save service channel from memorymux_extern
    input  wire [26:0] cart_addr,     // Byte softmap address; bit 0 ignored by SDRAM
    input  wire [31:0] cart_din,      // 32-bit write payload
    output wire [31:0] cart_dout,     // 32-bit read payload
    input  wire        cart_req,      // Request pulse
    input  wire        cart_cancel,   // Cancel pending/in-flight read response
    input  wire        cart_rnw,      // 1=read, 0=write
    output reg         cart_ready,    // 32-bit complete pulse
    output reg         cart_ready16,  // 16-bit complete pulse
    input  wire        cart_refresh,  // External refresh request from memorymux

    // Ready signal — high when init complete and controller can accept requests
    output wire        sdram_ready,

    // Write pending — high when a ch1 write is latched but not yet serviced
    output wire        wr_pending,

    // Physical SDRAM pins
    output wire [12:0] dram_a,
    output wire  [1:0] dram_ba,
    inout  wire [15:0] dram_dq,
    output wire  [1:0] dram_dqm,
    output wire        dram_clk,
    output wire        dram_cke,
    output wire        dram_ras_n,
    output wire        dram_cas_n,
    output wire        dram_we_n
);

// ============================================================
// SDRAM Configuration
// ============================================================

localparam BURST_COUNT    = 4;
localparam BURST_CODE     = 3'b010;
localparam ACCESS_TYPE    = 1'b0;     // Sequential
localparam CAS_LATENCY    = 3'd3; // CL2 is only rated through 83 MHz
localparam OP_MODE        = 2'b00;
localparam NO_WRITE_BURST = 1'b1;

localparam [12:0] MODE = {3'b000, NO_WRITE_BURST, OP_MODE, CAS_LATENCY, ACCESS_TYPE, BURST_CODE};

// AS4C32M16MSA-6BIN, initialization and AC characteristics. Count from
// PLL lock, with CKE high, NOP on the command pins and the DQ bus released.
// 20480 clocks at 100.66 MHz gives 203 us before PRECHARGE ALL.
localparam [14:0] INIT_PRECHARGE = 15'd20480;
localparam [14:0] INIT_REFRESH_1 = INIT_PRECHARGE + 15'd4;
localparam [14:0] INIT_REFRESH_2 = INIT_REFRESH_1 + 15'd9; // tRFC >= 80 ns
localparam [14:0] INIT_MODE      = INIT_REFRESH_2 + 15'd9;
localparam [14:0] INIT_EXT_MODE  = INIT_MODE + 15'd4;
localparam [14:0] INIT_DONE      = INIT_EXT_MODE + 15'd4;
// SDRAM: 8192 rows refreshed in 64 ms → 64e6 ns / 8192 = 7812.5 ns per row
// At 100.66 MHz (9.93 ns period): 7812.5 / 9.93 ≈ 787 cycles; 780 adds margin
localparam CYCLES_PER_REFRESH  = 15'd780;

// ============================================================
// Command Encoding: {nRAS, nCAS, nWE} (nCS tied low)
// ============================================================

localparam CMD_NOP          = 3'b111;
localparam CMD_ACTIVE       = 3'b011;
localparam CMD_READ         = 3'b101;
localparam CMD_WRITE        = 3'b100;
localparam CMD_PRECHARGE    = 3'b010;
localparam CMD_AUTO_REFRESH = 3'b001;
localparam CMD_LOAD_MODE    = 3'b000;

// ============================================================
// Output Registers
// ============================================================

reg [15:0] sd_dq;
reg        sd_dq_oe = 0;
reg [12:0] sd_addr;
reg   [1:0] sd_ba;
reg   [2:0] command;

assign dram_ras_n = command[2];
assign dram_cas_n = command[1];
assign dram_we_n  = command[0];
assign dram_cke   = 1'b1;
assign dram_dq    = sd_dq_oe ? sd_dq : 16'hZZZZ;
assign dram_a     = sd_addr;
assign dram_ba    = sd_ba;
assign dram_dqm   = sd_addr[12:11];

// ============================================================
// State Machine
// ============================================================

localparam STATE_STARTUP  = 4'd0;
localparam STATE_IDLE     = 4'd1;
localparam STATE_WAIT     = 4'd2;   // tRCD wait after ACTIVATE
localparam STATE_RW       = 4'd3;   // Issue READ or WRITE command
localparam STATE_IDLE_5   = 4'd4;
localparam STATE_IDLE_4   = 4'd5;
localparam STATE_IDLE_3   = 4'd6;
localparam STATE_IDLE_2   = 4'd7;
localparam STATE_IDLE_1   = 4'd8;   // Check refresh before returning to IDLE
localparam STATE_RFSH     = 4'd9;
localparam STATE_CH2_WR2  = 4'd10;  // Second 16-bit WRITE for ch2 32-bit writes
localparam STATE_RFSH_2   = 4'd11;
localparam STATE_RFSH_1   = 4'd12;
localparam STATE_FORCE    = 4'd13;

reg  [3:0] state = STATE_STARTUP;
reg [14:0] refresh_count = 0;

assign sdram_ready = (state != STATE_STARTUP);
assign wr_pending  = wr_rq;

// ============================================================
// Internal Registers
// ============================================================

reg        req_pending      = 0;
reg        req_is_write     = 0;
reg        req_is_ch2       = 0;  // Current request is ch2 (EWRAM)
reg        req_is_ch2_write = 0;  // Current request is ch2 write
reg        req_is_cart      = 0;  // Current request is cart/save service
reg        req_is_cart_write= 0;  // Current request is cart/save write
reg        req_cart_canceled= 0;  // Suppress a canceled read already dequeued
reg [31:0] req_wdata        = 0;

localparam CAPTURE_DELAY = CAS_LATENCY + BURST_COUNT;
reg [CAPTURE_DELAY:0] data_ready_delay = 0;
reg        capture_is_ch2   = 0;  // Read data should go to ch2_dout
reg        capture_is_cart  = 0;  // Read data should go to cart_dout
reg [15:0] dq_reg           = 0;
reg [12:0] cas_addr         = 0;

// The input register already holds each beat on its valid cycle. Forward
// that registered value to the cart and retain it for the following cycles.
// This keeps the original cart response latency at CL3 without sampling
// the pins early. Ch1 and Ch2 still use their own registered outputs.
reg [31:0] cart_hold;
assign cart_dout = {cart_ready   ? dq_reg : cart_hold[31:16],
                    cart_ready16 ? dq_reg : cart_hold[15:0]};

// Ch1 sticky request latches
reg        wr_rq      = 0;
reg [24:0] wr_rq_addr = 0;
reg [15:0] wr_rq_data = 0;
reg        rd_rq      = 0;
reg [24:0] rd_rq_addr = 0;

// Ch2 sticky request latches
reg        ch2_rd_rq   = 0;
reg        ch2_wr_rq   = 0;
reg [24:0] ch2_rq_addr = 0;
reg [31:0] ch2_rq_din  = 0;

// Cart sticky request latches
reg        cart_rq      = 0;
reg        cart_rq_rnw  = 1;
reg [26:0] cart_rq_addr = 0;
reg [31:0] cart_rq_din  = 0;

// Arbitrate before the clock edge so IDLE can issue ACTIVATE directly, as
// in MiSTer's accuracy controller. Busy requests retain their latched payload;
// the runtime cart channel can also start from a live request without waiting
// for its sticky latch. Keep the Pocket channel priority and address mapping.
localparam SERVICE_NONE = 3'd0, SERVICE_LOADER = 3'd1,
           SERVICE_CART = 3'd2, SERVICE_READ = 3'd3,
           SERVICE_EWRAM_READ = 3'd4, SERVICE_EWRAM_WRITE = 3'd5;
reg [2:0] service;
reg [24:0] service_addr;
reg [31:0] service_data;
reg service_write;
always @* begin
    service = SERVICE_NONE;
    service_addr = 0;
    service_data = 0;
    service_write = 0;
    if (wr_rq) begin
        service = SERVICE_LOADER;
        service_addr = wr_rq_addr;
        service_data = {16'd0, wr_rq_data};
        service_write = 1;
    end else if (cart_rq || cart_req) begin
        service = SERVICE_CART;
        service_addr = cart_rq ? cart_rq_addr[25:1] : cart_addr[25:1];
        service_data = cart_rq ? cart_rq_din : cart_din;
        service_write = cart_rq ? ~cart_rq_rnw : ~cart_rnw;
    end else if (rd_rq || rd_req) begin
        service = SERVICE_READ;
        // Save export releases the live address after its request pulse.
        service_addr = rd_rq ? {rd_rq_addr[23:0], 1'b0} : {rd_addr[23:0], 1'b0};
    end else if (ch2_rd_rq) begin
        service = SERVICE_EWRAM_READ;
        service_addr = {ch2_rq_addr[23:0], 1'b0};
    end else if (ch2_wr_rq) begin
        service = SERVICE_EWRAM_WRITE;
        service_addr = {ch2_rq_addr[23:0], 1'b0};
        service_data = ch2_rq_din;
        service_write = 1;
    end
end

// The live cartridge request includes a late speculative-fill decision.
// Compute row and bank together for every other source. This leaves
// only the final select on the path from the fill decision to both sets
// of ACTIVATE pins. A queued write or cart request still wins.
(* keep *) wire [14:0] other_row_bank =
    wr_rq                    ? wr_rq_addr[24:10]   :
    cart_rq                  ? cart_rq_addr[25:11] :
    rd_rq                    ? rd_rq_addr[23:9]    :
    rd_req                   ? rd_addr[23:9]       :
    (ch2_rd_rq || ch2_wr_rq) ? ch2_rq_addr[23:9]   : 15'b0;
wire live_cart_row = cart_req && !cart_rq && !wr_rq;

// The idle refresh decision also fans out to the request and state
// registers. Keep the non-idle CAS decode separate, so late refresh and
// EWRAM hints can feed the CAS pin register through one final LUT.
// PRECHARGE keeps CAS high, LOAD MODE and both startup refreshes assert it.
(* keep *) wire idle_cas_enable = !reset && state == STATE_IDLE &&
                                  (!ch2_urgent || refresh_count >= CYCLES_PER_REFRESH);
(* keep *) wire other_cas = !reset && (
    state == STATE_RW || state == STATE_CH2_WR2 ||
    state == STATE_FORCE ||
    (state == STATE_STARTUP && (
        refresh_count == INIT_REFRESH_1 ||
        refresh_count == INIT_REFRESH_2 ||
        refresh_count == INIT_MODE ||
        refresh_count == INIT_EXT_MODE)));

// ============================================================
// Main State Machine
// ============================================================

always @(posedge clk) begin
    // Defaults
    sd_dq_oe   <= 0;
    command    <= CMD_NOP;
    rd_ready   <= 0;
    ch2_ready  <= 0;
    cart_ready <= 0;
    cart_ready16 <= 0;

    refresh_count <= refresh_count + 1'd1;

    data_ready_delay <= data_ready_delay >> 1;

    dq_reg <= dram_dq;

    // Capture burst data — route to ch1, ch2, or cart.
    // Burst-4 returns 4 words. Ch2/cart use first 2 (one DWORD), ch1 uses all 4.
    if (data_ready_delay[4] && capture_is_cart)
        cart_ready16 <= 1;
    if (data_ready_delay[3]) begin
        if (capture_is_cart) begin
            cart_hold[15:0] <= dq_reg;
            cart_ready      <= 1;
        end else if (capture_is_ch2) begin
            ch2_dout[15:0]  <= dq_reg;
        end else begin
            rd_data[15:0]   <= dq_reg;
        end
    end
    if (data_ready_delay[2]) begin
        if (capture_is_cart) begin
            cart_hold[31:16] <= dq_reg;
        end else if (capture_is_ch2) begin
            ch2_dout[31:16] <= dq_reg;
            ch2_ready       <= 1;
        end else begin
            rd_data[31:16]  <= dq_reg;
        end
    end
    if (data_ready_delay[1]) begin
        if (!capture_is_ch2 && !capture_is_cart) begin
            rd_data_second[15:0] <= dq_reg;
            rd_ready             <= 1;
        end
    end
    if (data_ready_delay[0]) begin
        if (!capture_is_ch2 && !capture_is_cart) begin
            rd_data_second[31:16] <= dq_reg;
        end
        capture_is_ch2 <= 0; // Clear after all burst words processed
        capture_is_cart <= 0;
    end

    // Sticky request latches (MiSTer pattern)
    if (wr_req && state != STATE_STARTUP) begin
        wr_rq      <= 1;
        wr_rq_addr <= wr_addr;
        wr_rq_data <= wr_data;
    end
    rd_rq <= rd_rq | rd_req;
    if (rd_req) rd_rq_addr <= rd_addr;

    // Ch2 sticky latches
    if (ch2_rd) begin
        ch2_rd_rq  <= 1;
        ch2_rq_addr <= ch2_addr;
    end
    if (ch2_wr) begin
        ch2_wr_rq  <= 1;
        ch2_rq_addr <= ch2_addr;
        ch2_rq_din  <= ch2_din;
    end

    if (cart_cancel) begin
        cart_rq <= 0;
        // A refill can already be dequeued or have an ACTIVATE in flight.
        // Finish its physical SDRAM cycle, but never publish its response as
        // the replacement request's data. Cancel also wins on capture edges.
        if (req_pending && req_is_cart && !req_is_write)
            req_cart_canceled <= 1;
        cart_ready <= 0;
        cart_ready16 <= 0;
        if (capture_is_cart) begin
            data_ready_delay <= 0;
            capture_is_cart  <= 0;
        end
    end else if (cart_req && state != STATE_STARTUP) begin
        cart_rq      <= 1;
        cart_rq_rnw  <= cart_rnw;
        cart_rq_addr <= cart_addr;
        cart_rq_din  <= cart_din;
    end

    case (state)
        // --------------------------------------------------------
        // Startup / Initialization
        // --------------------------------------------------------
        STATE_STARTUP: begin
            sd_addr <= 0;
            sd_ba   <= 0;

            case (refresh_count)
                INIT_PRECHARGE: begin
                    command     <= CMD_PRECHARGE;
                    sd_addr[10] <= 1'b1;
                end
                INIT_REFRESH_1, INIT_REFRESH_2: command <= CMD_AUTO_REFRESH;
                INIT_MODE: begin
                    command <= CMD_LOAD_MODE;
                    sd_addr <= MODE;
                end
                INIT_EXT_MODE: begin
                    command <= CMD_LOAD_MODE;
                    sd_ba   <= 2'b10; // All banks, full drive strength
                end
                INIT_DONE: begin
                    state         <= STATE_IDLE;
                    refresh_count <= 0;
                end
                default: ;
            endcase
        end

        // --------------------------------------------------------
        // Idle — Service pending requests or refresh
        // --------------------------------------------------------
        STATE_IDLE: begin
            // Present the arbitrated row and bank on every idle edge.
            // ACTIVE samples them, NOP and AUTO REFRESH ignore them.
            // Keep the late refresh/cancel decision on the command path.
            // WAIT and RW retain the selected bank through the CAS command.
            {sd_addr, sd_ba} <= live_cart_row ? cart_addr[25:11] : other_row_bank;

            // The cart frontend offers frequent idle refresh opportunities.
            // A pending EWRAM read may defer those hints, but never refresh
            // that is due according to this controller's own age counter.
            if (cart_refresh && (!ch2_urgent || refresh_count >= CYCLES_PER_REFRESH)) begin
                state         <= STATE_RFSH;
                command       <= CMD_AUTO_REFRESH;
                refresh_count <= 0;
            end else if (refresh_count >= CYCLES_PER_REFRESH) begin
                state <= STATE_FORCE;
            end else if (service != SERVICE_NONE) begin
                req_pending       <= !(service == SERVICE_CART && cart_cancel);
                req_is_write      <= service_write;
                req_is_ch2        <= (service == SERVICE_EWRAM_READ || service == SERVICE_EWRAM_WRITE);
                req_is_ch2_write  <= (service == SERVICE_EWRAM_WRITE);
                req_is_cart       <= (service == SERVICE_CART);
                req_is_cart_write <= (service == SERVICE_CART && service_write);
                req_cart_canceled <= 0;
                req_wdata         <= service_data;
                case (service)
                    SERVICE_LOADER:      wr_rq <= 0;
                    SERVICE_CART:        cart_rq <= 0;
                    SERVICE_READ:        rd_rq <= 0;
                    SERVICE_EWRAM_READ:  ch2_rd_rq <= 0;
                    SERVICE_EWRAM_WRITE: ch2_wr_rq <= 0;
                    default: ;
                endcase

                // 32-bit writes precharge on their second word. All reads
                // and loader writes precharge automatically; cart reads keep
                // the odd-halfword address, while other reads are aligned.
                cas_addr <= {2'b00,
                             !(service_write && service != SERVICE_LOADER),
                             service_addr[9:0]};

                if (!(service == SERVICE_CART && cart_cancel)) begin
                    command <= CMD_ACTIVE;
                    state <= STATE_WAIT;
                end
            end
        end

        // --------------------------------------------------------
        // Wait — tRCD (RAS to CAS delay)
        // --------------------------------------------------------
        STATE_WAIT: state <= STATE_RW;

        // --------------------------------------------------------
        // Read/Write — Issue CAS command
        // --------------------------------------------------------
        STATE_RW: begin
            sd_addr <= cas_addr;

            if ((req_is_ch2 && req_is_ch2_write) || (req_is_cart && req_is_cart_write)) begin
                // 32-bit write: first word (low 16 bits)
                command <= CMD_WRITE;
                sd_dq_oe <= 1;
                sd_dq   <= req_wdata[15:0];
                state   <= STATE_CH2_WR2;
            end else if (req_is_write) begin
                // Ch1 16-bit write
                command     <= CMD_WRITE;
                sd_dq_oe    <= 1;
                sd_dq       <= req_wdata[15:0];
                req_pending <= 0;
                state       <= STATE_IDLE_5;
            end else begin
                // Read (ch1, ch2 or cart)
                command     <= CMD_READ;
                req_pending <= 0;
                if (!(req_is_cart && (req_cart_canceled || cart_cancel))) begin
                    if (req_is_ch2) capture_is_ch2 <= 1;
                    if (req_is_cart) capture_is_cart <= 1;
                    data_ready_delay[CAPTURE_DELAY] <= 1;
                end
                state       <= STATE_IDLE_5;
            end
        end

        // --------------------------------------------------------
        // Ch2 write: second word (high 16 bits)
        // --------------------------------------------------------
        STATE_CH2_WR2: begin
            command     <= CMD_WRITE;
            sd_dq_oe    <= 1;
            sd_dq       <= req_wdata[31:16];
            sd_addr     <= {2'b00, 1'b1, cas_addr[9:1], 1'b1}; // Auto-precharge, column+1
            req_pending <= 0;
            if (req_is_cart_write) begin
                cart_ready   <= 1;
                cart_ready16 <= 1;
            end else begin
                ch2_ready    <= 1;
            end
            state       <= STATE_IDLE_5;
        end

        // --------------------------------------------------------
        // Post-operation idle chain
        // --------------------------------------------------------
        STATE_IDLE_5: state <= STATE_IDLE_4;
        STATE_IDLE_4: state <= STATE_IDLE_3;
        STATE_IDLE_3: state <= STATE_IDLE_2;
        STATE_IDLE_2: state <= STATE_IDLE_1;

        // Finish the full burst and auto-precharge before forced refresh.
        STATE_IDLE_1: state <= refresh_count > CYCLES_PER_REFRESH ? STATE_FORCE : STATE_IDLE;

        // --------------------------------------------------------
        // Refresh
        // --------------------------------------------------------
        STATE_FORCE: begin
            state   <= STATE_RFSH;
            command <= CMD_AUTO_REFRESH;
            refresh_count <= refresh_count - CYCLES_PER_REFRESH + 1'd1;
        end
        // Eight NOPs before another command (9 clocks, tRFC >= 80 ns).
        STATE_RFSH:   state <= STATE_RFSH_2;
        STATE_RFSH_2: state <= STATE_RFSH_1;
        STATE_RFSH_1: state <= STATE_IDLE_5;
    endcase

    // Encode only the CAS bit independently of the shared state mux.
    // NOP and ACTIVE both leave CAS high on non-refresh IDLE cycles.
    command[1] <= !(other_cas || (idle_cas_enable && cart_refresh));

    // Reset
    if (reset) begin
        state            <= STATE_STARTUP;
        refresh_count    <= 0;
        command          <= CMD_NOP;
        sd_dq_oe         <= 0;
        rd_ready         <= 0;
        ch2_ready        <= 0;
        cart_ready       <= 0;
        cart_ready16     <= 0;
        data_ready_delay <= 0;
        capture_is_ch2   <= 0;
        capture_is_cart  <= 0;
        req_pending      <= 0;
        req_is_cart      <= 0;
        req_is_cart_write<= 0;
        req_cart_canceled<= 0;
        wr_rq            <= 0;
        rd_rq            <= 0;
        ch2_rd_rq        <= 0;
        ch2_wr_rq        <= 0;
        cart_rq          <= 0;
    end
end

// ============================================================
// SDRAM Clock Output — DDR clock forwarding through IOE
// ============================================================
// altddio_out routes the clock through the IOE's dedicated DDR output
// register, eliminating ~4.7ns of IC routing delay vs. a plain assign.
// datain_h=1 / datain_l=0 produces a clock that follows clk_sdram
// with only the IOE tCO delay (~0.5ns).

altddio_out #(
    .extend_oe_disable("OFF"),
    .intended_device_family("Cyclone V"),
    .invert_output("OFF"),
    .lpm_hint("UNUSED"),
    .lpm_type("altddio_out"),
    .oe_reg("UNREGISTERED"),
    .power_up_high("OFF"),
    .width(1)
) sdram_clk_fwd (
    .datain_h  (1'b1),
    .datain_l  (1'b0),
    .outclock  (clk_sdram),
    .dataout   (dram_clk),
    .aclr      (1'b0),
    .aset      (1'b0),
    .oe        (1'b1),
    .outclocken(1'b1),
    .sclr      (1'b0),
    .sset      (1'b0)
);

endmodule
