// Return one packed APF word from two SDRAM bytes, or route the RTC sidecar.

`timescale 1ns/1ps
`default_nettype none

module save_export (
    input  wire        clk_sys,
    input  wire        pll_core_locked,
    input  wire [23:0] save_size_sys,

    input  wire        save_unloader_rd,
    input  wire [27:0] save_unloader_addr,
    output wire [15:0] save_unloader_data,
    output wire        save_unloader_ready,
    output wire        save_export_active,

    output wire        rtc_read,
    input  wire [15:0] rtc_unload_word,

    output reg         save_export_rd_req,
    output reg  [24:0] save_export_rd_addr,
    input  wire        save_export_rd_ready,
    input  wire [7:0]  sdram_rd_byte
);
    // Cart data comes from runtime SDRAM; RTC is a separate sidecar slot.
    wire save_unload_is_cart = save_unloader_addr[27:24] == 4'h0 &&
                               save_unloader_addr[23:0] < save_size_sys;
    wire save_unload_is_rtc = save_unloader_addr[27:24] == 4'h1 &&
                              save_unloader_addr[23:0] < 24'd16;
    reg [15:0] save_cart_unload_data;
    assign rtc_read = save_unloader_rd && save_unload_is_rtc;
    assign save_unloader_data = save_unload_is_rtc ? rtc_unload_word :
                                save_unload_is_cart ? save_cart_unload_data : 16'd0;

    localparam SAVE_EXP_IDLE  = 3'd0;
    localparam SAVE_EXP_READ0 = 3'd1;
    localparam SAVE_EXP_WAIT0 = 3'd2;
    localparam SAVE_EXP_READ1 = 3'd3;
    localparam SAVE_EXP_WAIT1 = 3'd4;
    localparam SAVE_EXP_HOLD  = 3'd5;
    reg  [2:0]  save_export_state;
    assign save_unloader_ready = !save_unload_is_cart ||
                                 save_export_state == SAVE_EXP_HOLD;
    reg [24:0]  save_export_byte_addr;
    reg  [7:0]  save_export_byte0;

    always @(posedge clk_sys) begin
        save_export_rd_req <= 1'b0;
        if (~pll_core_locked) begin
            save_export_state <= SAVE_EXP_IDLE;
            save_cart_unload_data <= 16'hFFFF;
        end else begin
            if (save_unloader_rd && save_export_state == SAVE_EXP_IDLE) begin
                if (save_unload_is_cart) begin
                    save_export_byte_addr <= save_unloader_addr[24:0];
                    save_export_state     <= SAVE_EXP_READ0;
                end
            end

            case (save_export_state)
                SAVE_EXP_IDLE: begin
                end

                SAVE_EXP_READ0: begin
                    save_export_rd_req  <= 1'b1;
                    save_export_rd_addr <= save_export_byte_addr;
                    save_export_state   <= SAVE_EXP_WAIT0;
                end

                SAVE_EXP_WAIT0: begin
                    if (save_export_rd_ready) begin
                        save_export_byte0 <= sdram_rd_byte;
                        save_export_state <= SAVE_EXP_READ1;
                    end
                end

                SAVE_EXP_READ1: begin
                    save_export_rd_req  <= 1'b1;
                    save_export_rd_addr <= save_export_byte_addr + 25'd1;
                    save_export_state   <= SAVE_EXP_WAIT1;
                end

                SAVE_EXP_WAIT1: begin
                    if (save_export_rd_ready) begin
                        save_cart_unload_data <= {sdram_rd_byte, save_export_byte0};
                        save_export_state  <= SAVE_EXP_HOLD;
                    end
                end

                SAVE_EXP_HOLD: begin
                    // data_unloader holds read_en until it samples the word.
                    // Keep this response stable and issue only one read pair.
                    if (!save_unloader_rd)
                        save_export_state <= SAVE_EXP_IDLE;
                end

                default: begin
                    save_export_state   <= SAVE_EXP_IDLE;
                end
            endcase
        end
    end

    assign save_export_active = save_unloader_rd || (save_export_state != SAVE_EXP_IDLE);
endmodule

`default_nettype wire
