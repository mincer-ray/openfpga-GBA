// Pocket adaptation of MiSTer accuracy's synchronous internal EWRAM.
// Cache and SDRAM service run on clk6x. The native request is held for a
// clk1x cycle, and completion/data remain valid until the next request.
// Both clocks come from the same PLL and are timed as related clocks in SDC.
module ewram_bridge (
    input wire clk, clk1x, locked, reset,
    input wire ena, rnw,
    input wire [15:0] address,
    input wire [31:0] din,
    input wire [3:0] be,
    output reg [31:0] dout,
    output reg done,
    output reg sdram_rd, sdram_wr,
    output reg [24:0] sdram_addr,
    output reg [31:0] sdram_din,
    input wire [31:0] sdram_dout,
    input wire sdram_ready,
    output reg timeout_error,
    output wire read_urgent,
    output wire idle,
    input wire ff_select,
    input wire ff_phase_mask,
    output wire ff_idle
);
    // ROM occupies physical bytes 0x0080000..0x207FFFF after the save
    // softmap prefix. Place all 256 KiB of EWRAM immediately above it.
    // DWORD base 0x820000 = byte base 0x2080000; concatenation adds no adder.
    localparam [8:0] EWRAM_SDRAM_DWORD_PREFIX = 9'h082;
    // The memory mux registers completion in clk1x; the CPU consumes it on
    // the following clk1x edge. Capture data here on that completion edge,
    // giving the CPU datapath a full native cycle without delaying service.
    reg [31:0] service_dout;
    always @(posedge clk1x) dout <= service_dout;

    // Match the wrapper's PLL phase tracking. Phase 2 is sampled on the
    // third 6x edge after a native edge, giving the CPU address/rotate logic
    // three service periods to settle. SDC constrains this capture bank only.
    reg native_toggle=0, toggle_meta=0, toggle_sync=0;
    reg [2:0] phase=0;
    reg sampled_phase=0, phase_ready=0;
    // Mode changes occur only after idle, with native captures masked until
    // the selected clock cadence has settled. The SDRAM backend keeps running.
    wire capture_phase = !ff_phase_mask && phase_ready && phase==3'd2;
    (* preserve *) reg native_ena=0;
    (* preserve *) reg native_rnw;
    (* preserve *) reg [15:0] native_addr;
    (* preserve *) reg [31:0] native_din;
    (* preserve *) reg [3:0] native_be;
    always @(posedge clk1x) native_toggle <= ~native_toggle;
    always @(posedge clk) begin
        toggle_meta <= native_toggle;
        toggle_sync <= toggle_meta;
        if(!locked) phase_ready <= 0;
        else if(toggle_meta && !toggle_sync) phase_ready <= 1;
        if(toggle_meta && !toggle_sync) phase <= 3'd2;
        else if(phase==(ff_select ? 3'd2 : 3'd5)) phase <= 0;
        else phase <= phase + 3'd1;
        sampled_phase <= capture_phase;
        if(capture_phase) begin
            native_ena <= ena;
            native_rnw <= rnw;
            native_addr <= address;
            native_din <= din;
            native_be <= be;
        end
    end

    localparam FE_IDLE=0, FE_LOOKUP=1, FE_WAIT_FIFO=2, FE_WAIT_READ=3;
    reg [1:0] fe_state=FE_IDLE;
    reg request_seen=0;
    // Keep the accepted read active through lookup and any SDRAM wait.
    // Clear it on completion so SDRAM arbitration needs no FE state decode.
    (* preserve *) reg active_read=0;
    reg [15:0] held_addr;
    reg [31:0] held_din;
    reg [3:0] held_be;

    // Only phase-qualified inputs drive this 6x-domain scheduling hint.
    // Stop new speculative ROM fills as soon as a read is captured, including
    // cache lookup and any wait for earlier writes. Never interrupt a transfer.
    assign read_urgent = locked && !reset &&
        ((native_ena && native_rnw) || active_read);

    reg reset_prev=1;
    reg [7:0] generation=8'h01;
    reg cache_wr_pending=0;
    reg [10:0] cache_wr_addr;
    reg [48:0] cache_wr_data;
    wire [48:0] cache_q;
    // Retain the Pocket cache's split between the two 128 KiB halves.
    wire [10:0] cache_rd_addr = fe_state==FE_IDLE ?
        {native_addr[15],native_addr[9:0]} : {held_addr[15],held_addr[9:0]};
    wire cache_match = cache_q[48:41]==generation && cache_q[40:36]==held_addr[14:10];
    wire [3:0] valid_bytes = cache_match ? cache_q[35:32] : 4'b0;
    wire [31:0] cached_data = cache_match ? cache_q[31:0] : 32'b0;

    function automatic [31:0] merge_word(input [31:0] old_data, new_data, input [3:0] mask);
        integer lane;
        begin
            merge_word=old_data;
            for(lane=0;lane<4;lane=lane+1)
                if(mask[lane]) merge_word[lane*8+:8]=new_data[lane*8+:8];
        end
    endfunction

    reg fifo_wrreq=0, fifo_rdreq=0;
    wire fifo_full, fifo_empty;
    wire [51:0] fifo_q;
    // One service clock for both sides: no asynchronous pointer latency.
    scfifo #(
        .intended_device_family("Cyclone V"), .lpm_numwords(32),
        .lpm_showahead("OFF"), .lpm_type("scfifo"), .lpm_width(52),
        .lpm_widthu(5), .overflow_checking("ON"), .underflow_checking("ON"),
        .use_eab("ON"), .add_ram_output_register("OFF")
    ) write_fifo (
        .clock(clk), .aclr(~locked), .sclr(reset),
        .data({held_addr,held_be,held_din}), .wrreq(fifo_wrreq), .rdreq(fifo_rdreq),
        .q(fifo_q), .full(fifo_full), .empty(fifo_empty), .usedw(),
        .almost_full(), .almost_empty()
    );

    localparam MEM_IDLE=0, MEM_POP_WAIT=1, MEM_POP_ISSUE=2,
               MEM_READ=3, MEM_RMW=4, MEM_WRITE=5, MEM_DRAIN=6;
    reg [2:0] mem_state=MEM_IDLE;
    reg read_pending=0;
    // SDRAM registers its return data and ready strobe on this same clock.
    // Consume both together to keep a cold CL3 halfword within 3 native cycles.
    wire read_complete = mem_state==MEM_READ && sdram_ready;
    reg [15:0] write_addr;
    reg [31:0] write_data;
    reg [3:0] write_be;
    reg [9:0] wait_count=0;
    // Keep the existing immediate save-state idle test. The speed supervisor
    // samples on every service edge, so it must not sample the CPU's raw
    // address decode on the first edge. Observe both the qualified phase-2
    // request and an execution-clock copy of the outgoing request instead.
    // After pause they settle within six service clocks, before the 12-clock
    // quiet interval expires. FIFO and controller activity remain live.
    (* preserve *) reg request_at_exec = 1'b1;
    always @(posedge clk1x) request_at_exec <= ena;
    wire service_idle = fe_state==FE_IDLE && mem_state==MEM_IDLE && fifo_empty &&
                        !fifo_wrreq && !fifo_rdreq && !read_pending && !cache_wr_pending &&
                        !native_ena && !sdram_rd && !sdram_wr;
    assign idle = service_idle && !ena;
    assign ff_idle = service_idle && !request_at_exec;


    always @(posedge clk) begin
        cache_wr_pending <= 0;
        fifo_wrreq <= 0;
        reset_prev <= reset;
        if(sampled_phase && !native_ena) request_seen <= 0;

        if(!locked || reset) begin
            fe_state <= FE_IDLE;
            active_read <= 0;
            request_seen <= 0;
            done <= 0;
            service_dout <= 0;
            read_pending <= 0;
            if(reset && !reset_prev) generation <= generation + 8'd1;
        end else begin
            case(fe_state)
                FE_IDLE: if(sampled_phase && native_ena && !request_seen) begin
                    request_seen <= 1;
                    active_read <= native_rnw;
                    held_addr <= native_addr;
                    held_din <= native_din;
                    held_be <= native_be;
                    done <= 0;
                    fe_state <= FE_LOOKUP;
                end
                FE_LOOKUP: begin
                    if(!active_read) begin
                        cache_wr_pending <= 1;
                        cache_wr_addr <= {held_addr[15],held_addr[9:0]};
                        cache_wr_data <= {generation,held_addr[14:10],
                            valid_bytes | held_be,merge_word(cached_data,held_din,held_be)};
                        if(!fifo_full) begin
                            fifo_wrreq <= 1;
                            done <= 1;
                            fe_state <= FE_IDLE;
                        end else fe_state <= FE_WAIT_FIFO;
                    end else if(cache_match && (valid_bytes & held_be)==held_be) begin
                        active_read <= 0;
                        service_dout <= cached_data;
                        done <= 1;
                        fe_state <= FE_IDLE;
                    end else begin
                        read_pending <= 1;
                        fe_state <= FE_WAIT_READ;
                    end
                end
                FE_WAIT_FIFO: if(!fifo_full) begin
                    fifo_wrreq <= 1;
                    done <= 1;
                    fe_state <= FE_IDLE;
                end
                FE_WAIT_READ: if(read_complete) begin
                    active_read <= 0;
                    service_dout <= sdram_dout;
                    cache_wr_pending <= 1;
                    cache_wr_addr <= {held_addr[15],held_addr[9:0]};
                    cache_wr_data <= {generation,held_addr[14:10],4'hF,sdram_dout};
                    read_pending <= 0;
                    done <= 1;
                    fe_state <= FE_IDLE;
                end
                default: begin
                    fe_state <= FE_IDLE;
                    active_read <= 0;
                end
            endcase
        end
    end

    always @(posedge clk) begin
        sdram_rd <= 0;
        sdram_wr <= 0;
        fifo_rdreq <= 0;
        if(!locked) begin
            mem_state <= MEM_IDLE;
            timeout_error <= 0;
            wait_count <= 0;
        end else if(reset) begin
            // A soft reset cannot abort an operation already in the SDRAM
            // controller. Drain its completion before accepting new traffic.
            if(mem_state==MEM_READ || mem_state==MEM_RMW ||
               mem_state==MEM_WRITE || mem_state==MEM_DRAIN)
                mem_state <= sdram_ready ? MEM_IDLE : MEM_DRAIN;
            else mem_state <= MEM_IDLE;
            wait_count <= 0;
            timeout_error <= 0;
        end else begin
            if(mem_state==MEM_IDLE) wait_count <= 0;
            else if(!wait_count[9]) wait_count <= wait_count + 10'd1;
            else timeout_error <= 1;
            case(mem_state)
                MEM_IDLE: begin
                    // Read misses cannot pass previously acknowledged writes.
                    // Waiting for FIFO empty AND this idle state also fences
                    // a write already removed from the FIFO but still active.
                    if(!fifo_empty) begin
                        fifo_rdreq <= 1;
                        mem_state <= MEM_POP_WAIT;
                    end else if(read_pending) begin
                        sdram_addr <= {EWRAM_SDRAM_DWORD_PREFIX,held_addr};
                        sdram_rd <= 1;
                        mem_state <= MEM_READ;
                    end
                end
                MEM_POP_WAIT: mem_state <= MEM_POP_ISSUE;
                MEM_POP_ISSUE: begin
                    write_addr <= fifo_q[51:36];
                    write_be <= fifo_q[35:32];
                    write_data <= fifo_q[31:0];
                    sdram_addr <= {EWRAM_SDRAM_DWORD_PREFIX,fifo_q[51:36]};
                    if(fifo_q[35:32]==4'hF) begin
                        sdram_din <= fifo_q[31:0];
                        sdram_wr <= 1;
                        mem_state <= MEM_WRITE;
                    end else begin
                        sdram_rd <= 1;
                        mem_state <= MEM_RMW;
                    end
                end
                MEM_READ: if(sdram_ready) mem_state <= MEM_IDLE;
                MEM_RMW: if(sdram_ready) begin
                    sdram_addr <= {EWRAM_SDRAM_DWORD_PREFIX,write_addr};
                    sdram_din <= merge_word(sdram_dout,write_data,write_be);
                    sdram_wr <= 1;
                    mem_state <= MEM_WRITE;
                end
                MEM_WRITE: if(sdram_ready) mem_state <= MEM_IDLE;
                MEM_DRAIN: if(sdram_ready) mem_state <= MEM_IDLE;
                default: mem_state <= MEM_IDLE;
            endcase
        end
    end
altsyncram ewram_cache_ram_inst (
    .address_a      ( cache_wr_addr ),
    .address_b      ( cache_rd_addr ),
    .clock0         ( clk ),
    .clock1         ( clk ),
    .data_a         ( cache_wr_data ),
    .data_b         ( 49'd0 ),
    .wren_a         ( cache_wr_pending ),
    .wren_b         ( 1'b0 ),
    .q_a            ( ),
    .q_b            ( cache_q ),
    .aclr0          ( 1'b0 ),
    .aclr1          ( 1'b0 ),
    .addressstall_a ( 1'b0 ),
    .addressstall_b ( 1'b0 ),
    .byteena_a      ( 1'b1 ),
    .byteena_b      ( 1'b1 ),
    .clocken0       ( 1'b1 ),
    .clocken1       ( 1'b1 ),
    .clocken2       ( 1'b1 ),
    .clocken3       ( 1'b1 ),
    .eccstatus      ( ),
    .rden_a         ( 1'b1 ),
    .rden_b         ( 1'b1 )
);
defparam ewram_cache_ram_inst.address_reg_b = "CLOCK1",
    ewram_cache_ram_inst.clock_enable_input_a = "BYPASS",
    ewram_cache_ram_inst.clock_enable_input_b = "BYPASS",
    ewram_cache_ram_inst.clock_enable_output_a = "BYPASS",
    ewram_cache_ram_inst.clock_enable_output_b = "BYPASS",
    ewram_cache_ram_inst.indata_reg_b = "CLOCK1",
    ewram_cache_ram_inst.intended_device_family = "Cyclone V",
    ewram_cache_ram_inst.lpm_type = "altsyncram",
    ewram_cache_ram_inst.numwords_a = 2048,
    ewram_cache_ram_inst.numwords_b = 2048,
    ewram_cache_ram_inst.operation_mode = "BIDIR_DUAL_PORT",
    ewram_cache_ram_inst.outdata_aclr_a = "NONE",
    ewram_cache_ram_inst.outdata_aclr_b = "NONE",
    ewram_cache_ram_inst.outdata_reg_a = "UNREGISTERED",
    ewram_cache_ram_inst.outdata_reg_b = "UNREGISTERED",
    ewram_cache_ram_inst.power_up_uninitialized = "FALSE",
    ewram_cache_ram_inst.read_during_write_mode_port_a = "NEW_DATA_NO_NBE_READ",
    ewram_cache_ram_inst.read_during_write_mode_port_b = "NEW_DATA_NO_NBE_READ",
    ewram_cache_ram_inst.widthad_a = 11,
    ewram_cache_ram_inst.widthad_b = 11,
    ewram_cache_ram_inst.width_a = 49,
    ewram_cache_ram_inst.width_b = 49,
    ewram_cache_ram_inst.width_byteena_a = 1,
    ewram_cache_ram_inst.width_byteena_b = 1,
    ewram_cache_ram_inst.wrcontrol_wraddress_reg_b = "CLOCK1";

endmodule
