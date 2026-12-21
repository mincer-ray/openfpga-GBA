// Copy the cart save to a new file in /Saves/gba/common/cart-backups/ before
// a multiboot payload runs. Staged in the save area for save_export.
`default_nettype none
module cart_save_backup #(
    parameter [15:0] SLOT_ID     = 16'd12,
    parameter [31:0] SAVE_BRIDGE = 32'h2000_0000,
    parameter [31:0] PATH_BRIDGE = 32'h6000_0000
) (
    input  wire        clk_sys,
    input  wire        run,
    input  wire        flash_1m,
    input  wire [31:0] game_code,
    output reg         bus_owner = 0,
    output reg         bus_req = 0,
    output wire [27:0] bus_addr,
    output wire        bus_rnw,
    output wire [7:0]  bus_wdata,
    input  wire        bus_done,
    input  wire [7:0]  bus_rdata,
    input  wire        sdram_wr_blocked,
    output reg         sdram_wr_req = 0,
    output wire [24:0] sdram_wr_addr,
    output reg  [15:0] sdram_wr_data = 0,
    output wire        succeeded,
    output wire        failed,

    input  wire        clk_74a,
    input  wire        rtc_valid,
    input  wire [31:0] rtc_date_bcd,    // YYYYMMDD
    input  wire [31:0] rtc_time_bcd,    // [23:0] HHMMSS
    output wire        target_openfile,
    output wire        target_write,
    output wire [15:0] target_id,
    output wire [31:0] target_bridgeaddr,
    output wire [31:0] target_length,
    output wire [31:0] target_param_struct,
    input  wire        target_done,
    input  wire [2:0]  target_err,
    input  wire        bridge_rd,
    input  wire [31:0] bridge_addr,
    output reg  [31:0] path_rd_data = 0,
    output wire        export_active
);
    localparam [2:0] S_IDLE = 0, S_CMD = 1, S_CMD_WAIT = 2, S_READ = 3,
                     S_READ_WAIT = 4, S_STORE = 5, S_STORE_WAIT = 6, S_STAGED = 7;
    reg [2:0]  state = S_IDLE;
    reg [1:0]  step;
    reg        bank, restoring;
    reg [15:0] offset;
    reg [3:0]  wait_count;
    reg        staged = 0;

    // Flash 128K bank select, the only cart write: AA, 55, B0, bank.
    wire       command = state == S_CMD || state == S_CMD_WAIT;
    wire [15:0] command_addr = step == 1 ? 16'h2AAA : step == 3 ? 16'h0000 : 16'h5555;
    assign bus_addr  = {12'hE00, command ? command_addr : offset};
    assign bus_rnw   = !command;
    assign bus_wdata = step == 0 ? 8'hAA : step == 1 ? 8'h55 : step == 2 ? 8'hB0 : {7'd0, bank};
    // One byte per SDRAM word, as in the save softmap.
    assign sdram_wr_addr = {7'd0, bank, offset, 1'b0};

    always @(posedge clk_sys) begin
        bus_req <= 0;
        sdram_wr_req <= 0;
        if (!run) begin
            state <= S_IDLE;
            bus_owner <= 0;
            staged <= 0;
        end else begin
            case (state)
                S_IDLE: begin
                    bus_owner <= 1;
                    bank <= 0;
                    restoring <= 0;
                    offset <= 0;
                    step <= 0;
                    state <= flash_1m ? S_CMD : S_READ;
                end
                S_CMD: begin
                    bus_req <= 1;
                    state <= S_CMD_WAIT;
                end
                S_CMD_WAIT: if (bus_done) begin
                    step <= step + 2'd1;
                    state <= step != 3 ? S_CMD : restoring ? S_STAGED : S_READ;
                end
                S_READ: begin
                    bus_req <= 1;
                    state <= S_READ_WAIT;
                end
                S_READ_WAIT: if (bus_done) begin
                    sdram_wr_data <= {8'd0, bus_rdata};
                    state <= S_STORE;
                end
                S_STORE: if (!sdram_wr_blocked) begin
                    sdram_wr_req <= 1;
                    wait_count <= 4'd7;
                    state <= S_STORE_WAIT;
                end
                S_STORE_WAIT: begin
                    if (wait_count != 0) begin
                        wait_count <= wait_count - 4'd1;
                    end else if (!sdram_wr_blocked) begin
                        offset <= offset + 16'd1;
                        if (offset != 16'hFFFF) begin
                            state <= S_READ;
                        end else if (!flash_1m) begin
                            state <= S_STAGED;
                        end else begin
                            bank <= !bank;
                            restoring <= bank;
                            state <= S_CMD;
                        end
                    end
                end
                S_STAGED: begin
                    bus_owner <= 0;
                    staged <= 1;
                end
            endcase
        end
    end

    wire run_74, staged_74, flash_1m_74;
    synch_3 #(.WIDTH(3)) status_sync({run, staged, flash_1m}, {run_74, staged_74, flash_1m_74}, clk_74a);

    reg time_known = 0;
    always @(posedge clk_74a) if (rtc_valid) time_known <= 1;

    localparam [2:0] T_IDLE = 0, T_OPEN = 1, T_OPEN_WAIT = 2, T_WRITE = 3,
                     T_WRITE_WAIT = 4, T_OK = 5, T_FAIL = 6;
    reg [2:0]  tstate = T_IDLE;
    reg        done_low;
    reg [29:0] timeout; // ~14 s, then fail

    wire waiting = (tstate == T_IDLE && staged_74) || tstate == T_OPEN_WAIT || tstate == T_WRITE_WAIT;
    always @(posedge clk_74a) begin
        if (!run_74) begin
            tstate <= T_IDLE;
            timeout <= 0;
        end else begin
            if (waiting)
                timeout <= timeout + 30'd1;
            case (tstate)
                T_IDLE: if (staged_74 && time_known) tstate <= T_OPEN;
                T_OPEN, T_WRITE: begin
                    done_low <= 0;
                    timeout <= 0;
                    tstate <= tstate + 3'd1;
                end
                // done stays high from the last command until this one starts.
                T_OPEN_WAIT, T_WRITE_WAIT: begin
                    if (!target_done)
                        done_low <= 1;
                    else if (done_low)
                        // Open: 0 opened, 1 created.
                        tstate <= target_err == 0 || (tstate == T_OPEN_WAIT && target_err == 1) ?
                                  (tstate == T_OPEN_WAIT ? T_WRITE : T_OK) : T_FAIL;
                end
                default: ;
            endcase
            if (waiting && &timeout)
                tstate <= T_FAIL;
        end
    end

    wire [31:0] save_size = flash_1m_74 ? 32'h2_0000 : 32'h1_0000;
    assign target_openfile = tstate == T_OPEN;
    assign target_write = tstate == T_WRITE;
    assign target_id = SLOT_ID;
    assign target_bridgeaddr = SAVE_BRIDGE;
    assign target_length = save_size;
    assign target_param_struct = PATH_BRIDGE;
    assign export_active = tstate == T_WRITE_WAIT;

    // open_dataslot_file_t: path at 0x000, flags at 0x100, size at 0x104.
    // game_code is stable once staged is set, so it needs no sync.
    localparam [8*31-1:0] FOLDER = "/Saves/gba/common/cart-backups/";
    localparam [8*4-1:0]  EXTENSION = ".sav";
    function automatic [7:0] code_char(input [7:0] c);
        code_char = (c >= "0" && c <= "9") || (c >= "A" && c <= "Z") ? c : "_";
    endfunction
    function automatic [7:0] path_char(input [5:0] i);
        if (i < 31)                  path_char = FOLDER[8 * (30 - i) +: 8];
        else if (i < 35)             path_char = code_char(game_code[8 * (34 - i) +: 8]);
        else if (i == 35 || i == 44) path_char = "_";
        else if (i < 44)             path_char = {4'h3, rtc_date_bcd[4 * (43 - i) +: 4]};
        else if (i < 51)             path_char = {4'h3, rtc_time_bcd[4 * (50 - i) +: 4]};
        else if (i < 55)             path_char = EXTENSION[8 * (54 - i) +: 8];
        else                         path_char = 8'd0;
    endfunction

    wire [31:0] offset_74 = bridge_addr - PATH_BRIDGE;
    always @(posedge clk_74a) begin
        if (bridge_rd && bridge_addr[31:28] == PATH_BRIDGE[31:28]) begin
            if (offset_74 < 32'h40)
                path_rd_data <= {path_char({offset_74[5:2], 2'd0}), path_char({offset_74[5:2], 2'd1}),
                                 path_char({offset_74[5:2], 2'd2}), path_char({offset_74[5:2], 2'd3})};
            else if (offset_74 == 32'h100)
                path_rd_data <= 32'd3;
            else if (offset_74 == 32'h104)
                path_rd_data <= save_size;
            else
                path_rd_data <= 0;
        end
    end

    synch_3 #(.WIDTH(2)) result_sync({tstate == T_OK, tstate == T_FAIL}, {succeeded, failed}, clk_sys);
endmodule
`default_nettype wire
