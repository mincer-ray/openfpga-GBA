// Stage cartridge save words in PSRAM and initialize the runtime SDRAM image.

`timescale 1ns/1ps
`default_nettype none

module save_import (
    input  wire         clk_sys,
    input  wire         pll_core_locked,
    input  wire         new_dataslot_load_start,
    input  wire         loader_drained,

    input  wire         save_loader_wr,
    input  wire [27:0]  save_loader_addr,
    input  wire [15:0]  save_loader_data,
    input  wire [23:0]  save_size_sys,
    output wire         loader_ready,
    output wire         writes_idle,

    input  wire         psram_busy,
    input  wire         psram_read_avail,
    input  wire [15:0]  psram_data_out,
    output wire         psram_write_en,
    output wire         psram_read_en,
    output wire [15:0]  psram_word_addr,
    output reg  [15:0]  save_write_data,

    input  wire         rom_loader_wr,
    input  wire         sdram_wr_pending,
    output reg          save_init_wr_req,
    output reg  [24:0]  save_init_wr_addr,
    output reg  [15:0]  save_init_wr_data,

    output reg          save_data_received,
    output wire         full_save_loaded,
    output reg          save_sdram_init_done,
    output reg  [15:0]  save_boot_cache_valid,
    output reg  [127:0] save_boot_cache_data
);
    wire save_loader_is_cart = save_loader_addr[27:24] == 4'h0;
    // APF may send the save before the ROM. Stage up to 128 KiB and use the
    // final ROM detection result at the completion fence to exclude any footer.
    localparam [23:0] SAVE_SDRAM_PACKED_LIMIT_BYTES = 24'h02_0000;
    wire save_loader_is_body = save_loader_is_cart &&
                               save_loader_addr[23:0] < SAVE_SDRAM_PACKED_LIMIT_BYTES;

    localparam [1:0] SAVE_WR_IDLE  = 2'd0;
    localparam [1:0] SAVE_WR_GRANT = 2'd1;
    localparam [1:0] SAVE_WR_GUARD = 2'd2;
    localparam [1:0] SAVE_WR_WAIT  = 2'd3;
    reg [1:0] save_write_state;
    reg [15:0] save_write_word_addr;

    wire save_body_accept = save_loader_wr && save_loader_is_body;

    // The fence must also wait for the last staged write, even when the current
    // address belongs to a sidecar or footer that bypasses PSRAM.
    assign writes_idle = save_write_state == SAVE_WR_IDLE && !psram_busy;
    assign loader_ready = !save_loader_is_body || writes_idle;

    always @(posedge clk_sys) begin
        if (~pll_core_locked) begin
            save_write_state     <= SAVE_WR_IDLE;
            save_write_word_addr <= 16'd0;
            save_write_data      <= 16'd0;
        end else begin
            case (save_write_state)
                SAVE_WR_IDLE: if (save_body_accept) begin
                    save_write_word_addr <= save_loader_addr[16:1];
                    save_write_data      <= save_loader_data;
                    save_write_state     <= SAVE_WR_GRANT;
                end
                SAVE_WR_GRANT: save_write_state <= SAVE_WR_GUARD;
                SAVE_WR_GUARD: save_write_state <= SAVE_WR_WAIT;
                SAVE_WR_WAIT: if (!psram_busy)
                    save_write_state <= SAVE_WR_IDLE;
                default: save_write_state <= SAVE_WR_IDLE;
            endcase
        end
    end

    always @(posedge clk_sys) begin
        if (~pll_core_locked || new_dataslot_load_start)
            save_data_received <= 0;
        else if (save_body_accept)
            save_data_received <= 1;
    end

    // The loader holds the port through its grant, guard and busy cycles.
    // Copy reads only start after the ingress fence drains all writes.
    reg        save_init_psram_rd;
    reg [15:0] save_init_psram_addr;
    assign psram_write_en  = save_write_state == SAVE_WR_GRANT;
    assign psram_read_en   = save_write_state == SAVE_WR_IDLE && save_init_psram_rd;
    assign psram_word_addr = save_write_state == SAVE_WR_IDLE ?
                             save_init_psram_addr : save_write_word_addr;

    // Save import/no-save clear into the split-clock SDRAM save softmap.
    // Each packed save byte lives at expanded byte address packed_addr * 4, so the
    // SDRAM 16-bit word address is packed_addr * 2 and the save byte is bits [7:0].
    localparam SAVE_INIT_IDLE       = 4'd0;
    localparam SAVE_INIT_COPY_READ  = 4'd1;
    localparam SAVE_INIT_COPY_WAIT  = 4'd2;
    localparam SAVE_INIT_COPY_LO    = 4'd3;
    localparam SAVE_INIT_WAIT_LO    = 4'd4;
    localparam SAVE_INIT_COPY_HI    = 4'd5;
    localparam SAVE_INIT_WAIT_HI    = 4'd6;
    localparam SAVE_INIT_CLEAR      = 4'd7;
    localparam SAVE_INIT_WAIT_CLR   = 4'd8;
    localparam SAVE_INIT_DONE       = 4'd9;

    reg  [3:0]  save_init_state;
    reg [17:0]  save_loaded_bytes;
    reg [17:0]  save_copy_byte_addr;
    reg [15:0]  save_copy_word;
    reg [16:0]  save_clear_byte_addr;
    reg         save_clear_last;
    reg  [3:0]  save_init_wait;

    // A complete 128 KiB image reaches this bit on the final halfword.
    // A 64 KiB image with a legacy RTC footer cannot reach it.
    assign full_save_loaded = save_loaded_bytes[17];

    // The expanded save region ends at the ROM base. On a short import fill
    // every remaining byte with erased data, including the unused second bank.
    wire [17:0] save_copy_bytes = save_loaded_bytes < save_size_sys[17:0] ?
                                  save_loaded_bytes : save_size_sys[17:0];

    always @(posedge clk_sys) begin
        save_init_wr_req <= 1'b0;
        save_init_psram_rd <= 1'b0;

        if (~pll_core_locked || new_dataslot_load_start) begin
            save_init_state      <= SAVE_INIT_IDLE;
            save_loaded_bytes    <= 18'd0;
            save_copy_byte_addr  <= 18'd0;
            save_copy_word       <= 16'hFFFF;
            save_clear_byte_addr <= 17'd0;
            save_clear_last      <= 1'b0;
            save_init_wait       <= 4'd0;
            save_init_psram_addr <= 16'd0;
            save_sdram_init_done <= 1'b0;
            save_boot_cache_valid <= 16'd0;
            save_boot_cache_data  <= {16{8'hFF}};
        end else begin
            if (save_body_accept) begin
                save_loaded_bytes    <= save_loader_addr[17:0] + 18'd2;
                save_sdram_init_done <= 1'b0;
                if (save_loader_addr < 28'd16) begin
                    save_boot_cache_valid[save_loader_addr[3:0]] <= 1'b1;
                    save_boot_cache_data[save_loader_addr[3:0] * 8 +: 8] <= save_loader_data[7:0];
                end
                if (save_loader_addr < 28'd15) begin
                    save_boot_cache_valid[save_loader_addr[3:0] + 4'd1] <= 1'b1;
                    save_boot_cache_data[(save_loader_addr[3:0] + 4'd1) * 8 +: 8] <= save_loader_data[15:8];
                end
            end

            if (save_init_wait != 4'd0) begin
                save_init_wait <= save_init_wait - 4'd1;
            end else begin
                case (save_init_state)
                SAVE_INIT_IDLE: begin
                    if (loader_drained && save_data_received) begin
                        save_copy_byte_addr  <= 18'd0;
                        save_init_state      <= SAVE_INIT_COPY_READ;
                    end else if (loader_drained && !save_data_received) begin
                        save_clear_byte_addr <= 17'd0;
                        save_sdram_init_done <= 1'b0;
                        save_boot_cache_valid <= 16'hFFFF;
                        save_boot_cache_data  <= {16{8'hFF}};
                        save_init_state      <= SAVE_INIT_CLEAR;
                    end
                end

                SAVE_INIT_COPY_READ: begin
                    if (!psram_busy) begin
                        save_init_psram_rd   <= 1'b1;
                        save_init_psram_addr <= save_copy_byte_addr[16:1];
                        save_init_state      <= SAVE_INIT_COPY_WAIT;
                    end
                end

                SAVE_INIT_COPY_WAIT: begin
                    if (psram_read_avail) begin
                        save_copy_word  <= psram_data_out;
                        save_init_state <= SAVE_INIT_COPY_LO;
                    end
                end

                SAVE_INIT_COPY_LO: begin
                    if (!rom_loader_wr && !sdram_wr_pending) begin
                        save_init_wr_req  <= 1'b1;
                        save_init_wr_addr <= {6'd0, save_copy_byte_addr, 1'b0};
                        save_init_wr_data <= {8'd0, save_copy_word[7:0]};
                        save_init_wait    <= 4'd7;
                        save_init_state   <= SAVE_INIT_WAIT_LO;
                    end
                end

                SAVE_INIT_WAIT_LO: begin
                    if (!sdram_wr_pending)
                        save_init_state <= SAVE_INIT_COPY_HI;
                end

                SAVE_INIT_COPY_HI: begin
                    if (!rom_loader_wr && !sdram_wr_pending) begin
                        save_init_wr_req  <= 1'b1;
                        save_init_wr_addr <= {6'd0, save_copy_byte_addr, 1'b0} + 25'd2;
                        save_init_wr_data <= {8'd0, save_copy_word[15:8]};
                        save_init_wait    <= 4'd7;
                        save_init_state   <= SAVE_INIT_WAIT_HI;
                    end
                end

                SAVE_INIT_WAIT_HI: begin
                    if (!sdram_wr_pending) begin
                        if ((save_copy_byte_addr + 18'd2) >= save_copy_bytes) begin
                            if (save_copy_bytes == SAVE_SDRAM_PACKED_LIMIT_BYTES[17:0]) begin
                                save_sdram_init_done <= 1'b1;
                                save_init_state      <= SAVE_INIT_DONE;
                            end else begin
                                save_clear_byte_addr <= save_copy_bytes[16:0];
                                save_init_state      <= SAVE_INIT_CLEAR;
                            end
                        end else begin
                            save_copy_byte_addr <= save_copy_byte_addr + 18'd2;
                            save_init_state     <= SAVE_INIT_COPY_READ;
                        end
                    end
                end

                SAVE_INIT_CLEAR: begin
                    if (!rom_loader_wr && !sdram_wr_pending) begin
                        save_init_wr_req  <= 1'b1;
                        save_init_wr_addr <= {7'd0, save_clear_byte_addr, 1'b0};
                        save_init_wr_data <= 16'h00FF;
                        save_clear_last   <= (save_clear_byte_addr == 17'h1FFFF);
                        save_init_wait    <= 4'd7;
                        save_init_state   <= SAVE_INIT_WAIT_CLR;
                    end
                end

                SAVE_INIT_WAIT_CLR: begin
                    if (!sdram_wr_pending) begin
                        if (save_clear_last) begin
                            save_sdram_init_done <= 1'b1;
                            save_init_state      <= SAVE_INIT_DONE;
                        end else begin
                            save_clear_byte_addr <= save_clear_byte_addr + 17'd1;
                            save_init_state      <= SAVE_INIT_CLEAR;
                        end
                    end
                end

                SAVE_INIT_DONE: begin
                end
                endcase
            end
        end
    end
endmodule

`default_nettype wire
