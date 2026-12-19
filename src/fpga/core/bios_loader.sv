// Cross accepted BIOS halfwords into the native clock and assemble 4096 BRAM words.

`timescale 1ns/1ps
`default_nettype none

module bios_loader (
    input  wire        clk_sys,
    input  wire        clk_gba_1x,
    input  wire        ingress_accept,
    input  wire [27:0] ingress_addr,
    input  wire [15:0] ingress_data,
    output wire        bios_ingress_busy,
    output reg         bios_32_wr,
    output reg  [11:0] bios_32_addr,
    output reg  [31:0] bios_32_data
);
    reg         bios_loader_wr;
    reg  [27:0] bios_loader_addr;
    reg  [15:0] bios_loader_data;
    reg  [43:0] bios_ingress_payload;
    reg         bios_ingress_req = 1'b0;
    reg         bios_ingress_ack = 1'b0;
    reg         bios_ingress_captured = 1'b0;
    reg         bios_ingress_commit = 1'b0;
    wire        bios_ingress_req_1x;
    wire        bios_ingress_ack_6x;
    assign bios_ingress_busy = bios_ingress_req != bios_ingress_ack_6x;
    synch_3 bios_req_sync(.i(bios_ingress_req), .o(bios_ingress_req_1x), .clk(clk_gba_1x));
    synch_3 bios_ack_sync(.i(bios_ingress_ack), .o(bios_ingress_ack_6x), .clk(clk_sys));

    // One held payload per request. Backpressure prevents the fast ingress from
    // overrunning BIOS writes. Acknowledge after the pair converter and BRAM write
    // edges, so the shared fence includes the final committed word.
    always @(posedge clk_sys) begin
        if (ingress_accept) begin
            bios_ingress_payload <= {ingress_addr, ingress_data};
            bios_ingress_req <= ~bios_ingress_req;
        end
    end

    // Both execution clocks have rising edges coincident with clk_sys.
    // Stage the held word on the opposite service edge to avoid a short
    // hold path. The request still takes three execution clocks to cross,
    // and the source holds the word until the BRAM write is acknowledged.
    always @(negedge clk_sys)
        {bios_loader_addr, bios_loader_data} <= bios_ingress_payload;

    always @(posedge clk_gba_1x) begin
        bios_loader_wr <= 1'b0;
        bios_ingress_commit <= bios_ingress_captured;
        bios_ingress_ack <= bios_ingress_commit;
        if (bios_ingress_req_1x != bios_ingress_captured) begin
            bios_loader_wr <= 1'b1;
            bios_ingress_captured <= bios_ingress_req_1x;
        end
    end

    // BIOS 16→32 converter — gba_top has internal 4096×32-bit BIOS BRAM.
    reg [15:0] bios_buf;

    always @(posedge clk_gba_1x) begin
        bios_32_wr <= 0;
        if (bios_loader_wr) begin
            if (bios_loader_addr[1]) begin  // Second 16-bit word → write 32-bit
                bios_32_data <= {bios_loader_data, bios_buf};
                bios_32_addr <= bios_loader_addr[13:2];
                bios_32_wr   <= 1;
            end else begin
                bios_buf <= bios_loader_data;  // First 16-bit word → buffer
            end
        end
    end
endmodule

`default_nettype wire
