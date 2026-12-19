// One 100.66 MHz bus sequencer for ROM import and guest save/GPIO cycles.
// The execution-domain request registers hold addr and wdata until done.
`default_nettype none
module gamepak (
    input  wire        clk, enable, guest_reset,
    input  wire        wr_pending,
    output reg         rom_wr = 0,
    output reg  [23:0] rom_index = 0,      // halfwords
    output wire [15:0] rom_data,
    output reg         loaded = 0,
    output wire        invalid,
    output reg  [7:0]  progress = 0,     // 128 KiB page being copied

    input  wire        req, rnw, word_access, dma3,
    input  wire [27:0] addr,               // byte address
    input  wire [7:0]  wdata,
    output reg         done = 0,
    output reg  [31:0] rdata,

    input  wire [15:0] ad_in,
    input  wire [7:0]  high_in,
    output reg  [15:0] ad_out,
    output reg  [7:0]  high_out,
    output reg         ad_oe = 0,
    output reg         high_oe = 0,
    output reg         cs_n = 1,
    output reg         cs2_n = 1,
    output reg         rd_n = 1,
    output reg         wr_n = 1
);
    // Keep /CS asserted across sequential /RD pulses. Relatch every
    // 512 bytes, including each 128 KiB address-counter wrap.
    localparam [3:0] POWER = 0, IDLE = 1, ADDRESS = 2, LATCH = 3,
                     TURN = 4, ACCESS = 5, HOLD = 6, RELEASE = 7,
                     DRAIN = 8, INVALID = 9;
    localparam [4:0] GUARD = 11, STROBE = 27; // 12 and 28 cycles inclusive
    reg [3:0] state = POWER;
    reg [4:0] ticks;
    reg writing, save_bus, second_read, burst_end, last_word;
    reg serial_session = 0;
    reg [15:0] next_read_low;
    reg [7:0] write_byte;
    reg [7:0] header_sum;
    reg header_fixed;
    reg [15:0] ad_sample;
    reg [7:0] high_sample;
    reg dma_active;
    wire save = &addr[27:25]; // 0E/0F, byte-wide on A[23:16]
    wire serial = addr[27:24] == 4'hd && dma_active && !word_access;
    wire gpio = addr[27:4] == 24'h80000c &&
                (addr[3:1] == 2 || addr[3:1] == 3 || addr[3:1] == 4);
    assign rom_data = rdata[15:0];
    assign invalid = state == INVALID;

    always @(posedge clk) begin
        ad_sample <= ad_in;
        high_sample <= high_in;
        dma_active <= dma3;
        rom_wr <= 0;
        done <= 0;
        if (!enable) begin
            state <= POWER;
            rom_index <= 0;
            progress <= 0;
            loaded <= 0;
            serial_session <= 0;
            {ad_oe, high_oe} <= 2'b00;
            {cs_n, cs2_n, rd_n, wr_n} <= 4'hf;
        end else if (state == POWER) begin
            // Reuse the copy cursor for ~21 ms of power-up settling.
            rom_index <= rom_index + 1'b1;
            if (rom_index[21]) begin
                rom_index <= 0;
                header_sum <= 8'h19;
                header_fixed <= 0;
                state <= IDLE;
            end
        end else begin
            // The request pulse, index and data span the same cycle.
            if (rom_wr) begin
                // Ignore the power-up counter and hold the last page when
                // the cursor wraps during the final SDRAM drain.
                progress <= rom_index[23:16];
                rom_index <= rom_index + 1'b1;
                if (rom_index >= 'h50 && rom_index <= 'h5e)
                    header_sum <= header_sum + rom_data[7:0] + rom_data[15:8];
                if (rom_index == 'h59)
                    header_fixed <= rom_data[7:0] == 8'h96;
            end
            if (ticks != 0 && state != IDLE) begin
                ticks <= ticks - 1'b1;
            end else begin
                ticks <= GUARD;
                case (state)
                    IDLE: begin
                        if (!loaded) begin
                            {high_out, ad_out} <= rom_index;
                            {high_oe, ad_oe} <= 2'b11;
                            writing <= 0;
                            save_bus <= 0;
                            second_read <= 0;
                            state <= ADDRESS;
                        end else if (serial_session && ((!dma_active && !req) || guest_reset)) begin
                            serial_session <= 0;
                            cs_n <= 1;
                            ad_oe <= 0;
                            high_oe <= 0;
                        end else if (req && !guest_reset) begin
                            // Never turn a guest ROM store into a flash-cart
                            // command. Only the dedicated peripherals write.
                            if (!rnw && !(save || gpio || serial)) begin
                                done <= 1;
                            end else begin
                                save_bus <= save;
                                writing <= !rnw;
                                write_byte <= wdata;
                                second_read <= word_access && rnw && !save;
                                serial_session <= serial;
                                // DMA3 can stay active during preemption. The
                                // cart increments only the low 16 halfword
                                // address bits, so relatch on any read jump.
                                if (serial && rnw)
                                    next_read_low <= addr[16:1] + 1'b1;
                                // EEPROM writes keep /CS low even at a fixed address.
                                if (serial_session && serial && (writing == !rnw) &&
                                    (writing || {high_out, next_read_low} == addr[24:1])) begin
                                    ad_out <= {8'd0, wdata};
                                    state <= TURN;
                                end else begin
                                    cs_n <= 1;
                                    ad_out <= save ? addr[15:0] : addr[16:1];
                                    high_out <= save ? wdata : addr[24:17];
                                    ad_oe <= 1;
                                    high_oe <= !save || !rnw;
                                    state <= ADDRESS;
                                end
                            end
                        end
                    end
                    ADDRESS: begin
                        cs_n <= save_bus;
                        cs2_n <= !save_bus;
                        state <= LATCH;
                    end
                    LATCH: begin
                        if (!save_bus) begin
                            ad_oe <= writing;
                            ad_out <= {8'd0, write_byte};
                        end
                        state <= TURN;
                    end
                    TURN: begin
                        rd_n <= writing;
                        wr_n <= !writing;
                        ticks <= STROBE;
                        state <= ACCESS;
                    end
                    ACCESS: begin
                        // A boot read may stretch until the single pending
                        // SDRAM write slot is empty, including a refresh.
                        if (!loaded && wr_pending) begin
                            ticks <= 0;
                        end else begin
                            rd_n <= 1;
                            wr_n <= 1;
                            state <= HOLD;
                            if (!loaded) begin
                                rdata[15:0] <= ad_sample;
                                rom_wr <= 1;
                                burst_end <= &rom_index[7:0];
                                last_word <= &rom_index;
                            end else if (!writing) begin
                                if (save_bus)
                                    rdata <= {4{high_sample}};
                                else if (second_read || !word_access)
                                    rdata[15:0] <= ad_sample;
                                else
                                    rdata[31:16] <= ad_sample;
                            end
                        end
                    end
                    HOLD: begin
                        // A guest reset cannot cut /WR short or remove data
                        // at its rising edge. Finish the hold interval first.
                        if (!loaded && rom_index == 'h5f &&
                            (!header_fixed || header_sum != 0)) begin
                            cs_n <= 1;
                            high_oe <= 0;
                            state <= INVALID;
                        end else if ((!loaded && !burst_end) || second_read) begin
                            second_read <= 0;
                            rd_n <= 0;
                            ticks <= STROBE;
                            state <= ACCESS;
                        end else if (serial_session && dma_active && !guest_reset) begin
                            done <= 1;
                            state <= IDLE;
                        end else begin
                            cs_n <= 1;
                            cs2_n <= 1;
                            serial_session <= 0;
                            state <= RELEASE;
                        end
                    end
                    RELEASE: begin
                        ad_oe <= 0;
                        high_oe <= 0;
                        done <= loaded;
                        state <= (!loaded && last_word) ? DRAIN : IDLE;
                    end
                    DRAIN: if (!wr_pending) begin
                        loaded <= 1;
                        state <= IDLE;
                    end
                    default: state <= INVALID; // Bad header. Remain deselected.
                endcase
            end
        end
    end
endmodule
`default_nettype wire
