// One outstanding state-storage transaction across the native/service clocks.
// Payloads remain held until the response toggle has crossed back.
module savestate_cdc (
    input wire clk_native, clk_service, reset,
    input wire save_service, load_service, pause_service,
    output reg save_native, load_native,
    output wire pause_native,
    input wire busy_native, load_done_native,
    output wire busy_service,
    output reg load_done_service,
    input wire [63:0] data_native,
    input wire [25:0] addr_native,
    input wire rnw_native, req_native,
    input wire [7:0] be_native,
    output reg [63:0] data_service,
    output reg [25:0] addr_service,
    output reg rnw_service, req_service,
    output reg [7:0] be_service,
    input wire [63:0] response_service,
    input wire ack_service,
    output reg [63:0] response_native,
    output reg ack_native
);
    initial begin
        save_native=0; load_native=0; load_done_service=0;
        data_service=0; addr_service=0; rnw_service=0; req_service=0;
        be_service=0; response_native=0; ack_native=0;
    end
    reg [1:0] command=0, command_seen=0;
    wire [1:0] command_sync;
    reg request_toggle=0,response_toggle=0,done_toggle=0;
    reg request_seen=0,response_seen=0,done_seen=0;
    wire request_sync,response_sync,done_sync;
    reg [98:0] request_payload=0;
    // Native and service rising edges coincide. Sample the held bundle on the
    // opposite service edge to avoid a zero-edge 1x-to-6x hold path. The request
    // toggle still takes three synchronizer stages before this sample is used;
    // downstream payload/req outputs retain their service rising-edge timing.
    (* preserve *) reg [98:0] request_payload_service=0;
    reg [63:0] response_payload=0;
    synch_3 #(.WIDTH(2)) cmd_sync(.i(command), .o(command_sync), .clk(clk_native));
    synch_3 pause_sync(.i(pause_service), .o(pause_native), .clk(clk_native));
    synch_3 busy_sync(.i(busy_native), .o(busy_service), .clk(clk_service));
    synch_3 req_sync(.i(request_toggle), .o(request_sync), .clk(clk_service));
    synch_3 ack_sync(.i(response_toggle), .o(response_sync), .clk(clk_native));
    synch_3 done_sync_i(.i(done_toggle), .o(done_sync), .clk(clk_service));
    always @(negedge clk_service)
        request_payload_service<=request_payload;
    always @(posedge clk_native) begin
        save_native<=0;load_native<=0;ack_native<=0;
        if(reset) begin
            command_seen<=0;request_toggle<=0;response_seen<=0;done_toggle<=0;
        end else begin
            if(command_sync!=command_seen) begin
                save_native<=command_sync[0]^command_seen[0];
                load_native<=command_sync[1]^command_seen[1];
                command_seen<=command_sync;
            end
            if(req_native) begin
                request_payload<={data_native,addr_native,rnw_native,be_native};
                request_toggle<=~request_toggle;
            end
            if(response_sync!=response_seen) begin
                response_native<=response_payload;
                ack_native<=1;
                response_seen<=response_sync;
            end
            if(load_done_native) done_toggle<=~done_toggle;
        end
    end
    reg reset_service = 1;
    always @(posedge clk_service) begin
        reset_service<=reset;
        req_service<=0;load_done_service<=0;
        if(reset_service) begin
            command<=0;request_seen<=0;response_toggle<=0;done_seen<=0;
        end else begin
            if(save_service) command[0]<=~command[0];
            if(load_service) command[1]<=~command[1];
            if(request_sync!=request_seen) begin
                {data_service,addr_service,rnw_service,be_service}<=request_payload_service;
                req_service<=1;
                request_seen<=request_sync;
            end
            if(ack_service) begin
                response_payload<=response_service;
                response_toggle<=~response_toggle;
            end
            if(done_sync!=done_seen) begin
                load_done_service<=1;
                done_seen<=done_sync;
            end
        end
    end
endmodule
