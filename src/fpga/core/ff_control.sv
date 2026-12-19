// Switch between 1x and 2x only after execution pauses and memory drains.
// All inputs except exec_toggle_async are already in the fixed service domain.
// Clock switching itself belongs in Cyclone V ALTCLKCTRL, never a fabric mux.
module speed_switch (
    input wire clk_service, reset_pll,
    input wire requested_fast, force_native,
    input wire paused, memory_idle,
    input wire exec_toggle_async,
    output reg select_fast = 0,
    output wire pause_request, fill_inhibit, phase_mask,
    output wire native_ready, switching,
    output reg [1:0] state = 0
);
    localparam [1:0] RUN=0, DRAIN=1, CHANGE=2, VERIFY=3;
    wire target_fast = requested_fast && !force_native;
    reg next_fast=0;
    reg [3:0] quiet=0;
    reg [3:0] good_intervals=0;
    reg [7:0] interval=0;
    reg edge_seen=0;
    reg startup_done=0;
    reg [2:0] exec_sync=0;
    wire exec_edge = exec_sync[2] ^ exec_sync[1];
    wire [7:0] expected_interval = select_fast ? 8'd3 : 8'd6;

    assign pause_request = !startup_done || state != RUN;
    assign fill_inhibit = !startup_done || state != RUN;
    assign phase_mask = !startup_done || state == CHANGE || state == VERIFY;
    assign switching = state != RUN;
    assign native_ready = startup_done && !reset_pll && state == RUN && !select_fast;

    always @(posedge clk_service or posedge reset_pll) begin
        if (reset_pll) begin
            exec_sync <= 0;
            state <= RUN;
            select_fast <= 0;
            next_fast <= 0;
            quiet <= 0;
            good_intervals <= 0;
            interval <= 0;
            edge_seen <= 0;
            startup_done <= 0;
        end else begin
            exec_sync <= {exec_sync[1:0],exec_toggle_async};
            if(!startup_done) begin
                // The vendor mux can initially emit bootstrap-clock edges.
                // Verify the normal cadence before advertising readiness. Any
                // pending fast request must subsequently pass RUN -> DRAIN.
                if(interval != 255) interval <= interval+1'b1;
                if(exec_edge) begin
                    interval <= 0;
                    edge_seen <= 1;
                    if(edge_seen && interval+1'b1 == 8'd6) begin
                        if(good_intervals == 5) startup_done <= 1;
                        else good_intervals <= good_intervals+1'b1;
                    end else good_intervals <= 0;
                end
            end else case(state)
                RUN: if(target_fast != select_fast) begin
                    next_fast <= target_fast;
                    quiet <= 0;
                    state <= DRAIN;
                end
                DRAIN: begin
                    next_fast <= target_fast;
                    if(target_fast == select_fast) state <= RUN;
                    else if(paused && memory_idle) begin
                        // Two old normal periods: flush registered idle status,
                        // GPIO completion, frontend request and write-FIFO tails.
                        if(quiet == 11) state <= CHANGE;
                        else quiet <= quiet+1'b1;
                    end else quiet <= 0;
                end
                CHANGE: begin
                    // Even if a blocker arrived now, finish this quiescent switch
                    // and return to native before allowing console execution.
                    select_fast <= next_fast;
                    good_intervals <= 0;
                    interval <= 0;
                    edge_seen <= 0;
                    state <= VERIFY;
                end
                VERIFY: begin
                    if(interval != 255) interval <= interval+1'b1;
                    if(exec_edge) begin
                        interval <= 0;
                        edge_seen <= 1;
                        if(edge_seen && interval+1'b1 == expected_interval) begin
                            if(good_intervals == 5) begin
                                if(target_fast != select_fast) begin
                                    next_fast <= target_fast;
                                    state <= CHANGE;
                                end else state <= RUN;
                            end else good_intervals <= good_intervals+1'b1;
                        end else good_intervals <= 0;
                    end
                end
            endcase
        end
    end
endmodule

module ff_control (
    input wire clk_service, clk_native, clk_exec, locked, game_reset,
    input wire requested, audio_enabled, link_active, loader_busy, export_active, video_busy,
    input wire cart_idle, ewram_idle, paused, parked, ss_save, ss_load, ss_loading, ss_busy,
    output wire exec_save, exec_load,
    output reg hold_reset = 1'b1,
    output wire select_fast, mask, pause_exec, inhibit_fills, mute, wall_tick,
    output wire [7:0] elapsed
);
    wire native_ready, pause_request, switching;
    wire [1:0] switch_state;
    reg [2:0] pause_x=7, ready_x=0, reset_s=7, requested_s=0, paused_s=0;
    reg [1:0] idle_s=0;
    reg exec_toggle=0;
    // Release the two reset domains only on local edges. A lost lock
    // invalidates the previous clock measurement even if the mux stops.
    reg [2:0] lock_s=0, lock_x=0;
    always @(posedge clk_service or negedge locked)
        if(!locked) lock_s <= 0;
        else lock_s <= {lock_s[1:0],1'b1};
    always @(posedge clk_exec or negedge locked)
        if(!locked) lock_x <= 0;
        else lock_x <= {lock_x[1:0],1'b1};
    wire exec_ok = lock_x[2];
    reg wall_valid = 0;
    always @(posedge clk_exec) exec_toggle <= ~exec_toggle;
    // PLL loss can stop the selected clock. Reassert reset and invalidate
    // the ready pipeline even if the mux emits no further execution edges.
    always @(posedge clk_exec or negedge exec_ok) begin
        if(!exec_ok) begin
            wall_valid <= 0;
            pause_x <= 3'b111;
            ready_x <= 0;
            hold_reset <= 1;
        end else begin
            pause_x <= {pause_x[1:0],pause_request};
            ready_x <= {ready_x[1:0],native_ready};
            if(ready_x[2]) begin
                hold_reset <= 0;
                wall_valid <= 1;
            end
            else if(game_reset) hold_reset <= 1;
        end
    end
    assign pause_exec=pause_x[2];
    always @(posedge clk_service) begin
        reset_s <= {reset_s[1:0],game_reset};
        requested_s <= {requested_s[1:0],requested};
        paused_s <= {paused_s[1:0],paused};
        idle_s <= {idle_s[0],cart_idle && ewram_idle};
    end

    // Only a verified 2x run starts a session. A serial guard or save can
    // force 1x without ending it. A request blocked from the start stays audible.
    wire reset_active=reset_s[2];
    reg fast_session=0;
    always @(posedge clk_service) begin
        if (!lock_s[2] || reset_active || !requested_s[2]) fast_session <= 0;
        else if (select_fast && !switching) fast_session <= 1;
    end
    assign mute = switching || (!audio_enabled && (select_fast || fast_session));

    // The APF controller admits one command. Keep the original native
    // pulse path, and save a pulse issued during FF until native is ready.
    reg pending_save=0, pending_load=0, awaiting_busy=0;
    assign exec_save = native_ready && (ss_save || pending_save);
    assign exec_load = native_ready && (ss_load || pending_load);
    always @(posedge clk_service) begin
        if(!locked || reset_active) begin
            pending_save <= 0;
            pending_load <= 0;
            awaiting_busy <= 0;
        end else begin
            if(ss_save && !native_ready) pending_save <= 1;
            if(ss_load && !native_ready) pending_load <= 1;
            if(exec_save) pending_save <= 0;
            if(exec_load) pending_load <= 0;
            if(ss_save || ss_load) awaiting_busy <= 1;
            else if(ss_busy) awaiting_busy <= 0;
        end
    end
    // An intercepted I/O transfer keeps native mode selected until it
    // can execute. Cover the time from replay through serial guard reload.
    reg [2:0] parked_s=0;
    reg [5:0] park_guard=0;
    always @(posedge clk_service) begin
        parked_s <= {parked_s[1:0],parked};
        if(!locked || reset_active) park_guard <= 0;
        else if(parked_s[2]) park_guard <= 6'd63;
        else if(park_guard!=0) park_guard <= park_guard-1'b1;
    end
    wire force_native = reset_active || video_busy || parked_s[2] || park_guard!=0 || link_active || loader_busy || export_active ||
                        ss_save || ss_load || pending_save || pending_load ||
                        awaiting_busy || ss_busy || ss_loading;
    speed_switch switcher (
        .clk_service(clk_service), .reset_pll(!lock_s[2]),
        .requested_fast(requested_s[2]), .force_native(force_native),
        .paused(paused_s[2] || reset_active), .memory_idle(idle_s[1] || reset_active),
        .exec_toggle_async(exec_toggle), .select_fast(select_fast),
        .pause_request(pause_request), .fill_inhibit(inhibit_fills), .phase_mask(mask),
        .native_ready(native_ready), .switching(switching), .state(switch_state)
    );

    // Fixed service phases, aligned to native even while execution is stopped.
    // Phase 0 is sampled one service period after a native rising edge.
    reg native_toggle=0;
    reg [1:0] ref_sync=0;
    reg [2:0] phase=0;
    always @(posedge clk_native) native_toggle <= ~native_toggle;
    always @(posedge clk_service) begin
        ref_sync <= {ref_sync[0],native_toggle};
        if(ref_sync[0] && !ref_sync[1]) phase <= 3'd2;
        else if(phase==5) phase <= 0;
        else phase <= phase+1'b1;
    end
    assign wall_tick = phase==4;
    // Never sample a counter change on the /3 or /6 rising edge.
    reg [7:0] produced=0, consumed=0;
    always @(posedge clk_service) if(phase==0) produced <= produced+1'b1;
    always @(posedge clk_exec) consumed <= produced;
    // A game reset does not stop the physical RTC. Only discard samples
    // from startup or lost PLL lock, when the wall reference is invalid.
    assign elapsed = wall_valid ? produced-consumed : 8'd0;
endmodule
