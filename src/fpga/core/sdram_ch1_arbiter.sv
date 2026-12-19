// Share SDRAM channel 1 between boot loading, save export and state staging.

`timescale 1ns/1ps
`default_nettype none

module sdram_ch1_arbiter (
    input  wire        clk_sys,
    input  wire        pll_core_locked,

    input  wire        rom_loader_wr,
    input  wire [24:0] rom_word_addr,
    input  wire [15:0] rom_loader_data,
    input  wire        save_init_wr_req,
    input  wire [24:0] save_init_wr_addr,
    input  wire [15:0] save_init_wr_data,
    input  wire        ss_sdram_wr_req,
    input  wire [24:0] ss_sdram_wr_addr,
    input  wire [15:0] ss_sdram_wr_data,
    output wire        sdram_wr_req_mux,
    output wire [24:0] sdram_wr_addr_mux,
    output wire [15:0] sdram_wr_data_mux,

    input  wire        save_export_rd_req,
    input  wire [24:0] save_export_rd_addr,
    output wire        save_export_rd_ready,
    input  wire        ss_sdram_rd_req,
    input  wire [24:0] ss_sdram_rd_addr,
    output wire        ss_sdram_rd_ready,
    output reg         sdram_rd_req_mux = 1'b0,
    output reg  [24:0] sdram_rd_addr_mux,
    input  wire        sdram_rd_ready
);
    // Write addresses are halfwords. During a cartridge wake, core_top
    // reserves each state write before the boot writers issue their pulses.
    assign sdram_wr_req_mux = rom_loader_wr | save_init_wr_req | ss_sdram_wr_req;
    assign sdram_wr_addr_mux = rom_loader_wr    ? rom_word_addr :
                               save_init_wr_req ? save_init_wr_addr : ss_sdram_wr_addr;
    assign sdram_wr_data_mux = rom_loader_wr    ? rom_loader_data :
                               save_init_wr_req ? save_init_wr_data : ss_sdram_wr_data;

    // Each reader has one pending slot. Export wins a simultaneous request.
    // Keep the owner until SDRAM responds so only that client sees ready.
    reg ch1_read_busy = 0, ch1_read_state_owner = 0;
    reg export_read_pending = 0, state_read_pending = 0;
    reg [24:0] export_read_addr, state_read_addr;
    assign save_export_rd_ready = sdram_rd_ready && ch1_read_busy && !ch1_read_state_owner;
    assign ss_sdram_rd_ready = sdram_rd_ready && ch1_read_busy && ch1_read_state_owner;
    always @(posedge clk_sys) begin
        sdram_rd_req_mux <= 0;
        if (!pll_core_locked) begin
            ch1_read_busy <= 0;
            export_read_pending <= 0;
            state_read_pending <= 0;
        end else begin
            if (save_export_rd_req) begin
                export_read_pending <= 1;
                export_read_addr <= save_export_rd_addr;
            end
            if (ss_sdram_rd_req) begin
                state_read_pending <= 1;
                state_read_addr <= ss_sdram_rd_addr;
            end
            if (sdram_rd_ready) ch1_read_busy <= 0;
            if (!ch1_read_busy && (export_read_pending || state_read_pending)) begin
                ch1_read_busy <= 1;
                sdram_rd_req_mux <= 1;
                ch1_read_state_owner <= !export_read_pending;
                if (export_read_pending) begin
                    sdram_rd_addr_mux <= export_read_addr;
                    export_read_pending <= 0;
                end else begin
                    sdram_rd_addr_mux <= state_read_addr;
                    state_read_pending <= 0;
                end
            end
        end
    end
endmodule

`default_nettype wire
