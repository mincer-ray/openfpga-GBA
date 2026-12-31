`timescale 1ns/1ps
// Testbench: edgba_bridge against a behavioural EverDrive GBA PRO model.
module tb;

reg clk = 0;
always #6.7 clk = ~clk;          // ~74.6 MHz

reg        enable = 0, auto_setup = 1, cfg_tilt = 1, cfg_gyro = 0, diag = 0;
reg        host_req = 0, host_rnw = 1;
reg  [7:0] host_addr = 0;
reg [15:0] host_wdata = 0;
wire       host_ack;
wire [15:0] host_rdata;
wire       ready, gave_up, gpio_fwd, tilt_valid, tilt_update;
wire [11:0] tilt_x, tilt_y;
wire [15:0] ad_out; wire ad_oe; wire [7:0] ahi_out; wire ahi_oe;
wire cs_n, rd_n, wr_n, cs2_n, phi;

// cart drives the buses only while selected and /RD is low
reg  [15:0] cart_ad;  reg cart_ad_en = 0;
reg  [7:0]  cart_dq;  reg cart_dq_en = 0;
wire [15:0] ad_bus  = ad_oe  ? ad_out  : (cart_ad_en ? cart_ad : 16'hzzzz);
wire [7:0]  ahi_bus = ahi_oe ? ahi_out : (cart_dq_en ? cart_dq : 8'hzz);

integer bus_conflicts = 0;
always @(posedge clk) begin
    if (ad_oe && cart_ad_en) bus_conflicts = bus_conflicts + 1;
    if (ahi_oe && cart_dq_en) bus_conflicts = bus_conflicts + 1;
end

edgba_bridge #(.CLK_HZ(100_000), .T(4)) dut (
    .clk(clk), .enable(enable), .auto_setup(auto_setup), .cfg_tilt(cfg_tilt),
    .cfg_gyro(cfg_gyro), .diag(diag),
    .host_req(host_req), .host_rnw(host_rnw), .host_addr(host_addr), .host_wdata(host_wdata),
    .host_ack(host_ack), .host_rdata(host_rdata),
    .ready(ready), .gave_up(gave_up), .gpio_fwd(gpio_fwd), .tilt_x(tilt_x), .tilt_y(tilt_y),
    .tilt_valid(tilt_valid), .tilt_update(tilt_update),
    .ad_out(ad_out), .ad_oe(ad_oe), .ad_in(ad_bus), .ahi_out(ahi_out), .ahi_oe(ahi_oe),
    .ahi_in(ahi_bus), .cs_n(cs_n), .rd_n(rd_n), .wr_n(wr_n), .cs2_n(cs2_n), .phi(phi));

`include "everdrive_model.svh"

// ---------------- host helpers ----------------
task automatic host(input rnw, input [7:0] a, input [15:0] d, output [15:0] r);
    begin
        @(posedge clk); host_req <= 1; host_rnw <= rnw; host_addr <= a; host_wdata <= d;
        @(posedge clk); while (!host_ack) @(posedge clk);
        r = host_rdata; host_req <= 0;
        @(posedge clk);
    end
endtask

reg [15:0] r;
integer fails = 0;
task check(input cond, input [8*64-1:0] msg); begin
    if (!cond) begin fails = fails + 1; $display("FAIL: %0s", msg); end
    else $display("ok: %0s", msg);
end endtask

initial begin
    // 1. auto launch with tilt
    repeat (20) @(posedge clk);
    enable = 1;
    wait (ready || dut.state == 2'd3); @(posedge clk);
    check(ready, "auto launch reaches run state");
    check(boot_keys == 1 && !boot1, "boot key takes the cart out of BOOT1");
    check(cmode == 8'hAA, "cart left in CMOD_GAME");
    check(launched && til_en && !gyr_en, "launched with til_en only");
    check(paths[0] == "pocketsensor.gba", "ROM path");
    wait (tilt_valid);
    check(tilt_x == 12'h3A5 && tilt_y == 12'h39B, "tilt sample X=3A5 Y=39B");
    repeat (3) @(posedge tilt_update);
    check(dut.tilt_count >= 4, "tilt keeps polling");

    // 2. gyro: GPIO forwarding through the host channel
    enable = 0; repeat (10) @(posedge clk);
    // relaunch from an unlocked menu, as when the test ROM booted the cart first (test 4)
    cfg_tilt = 0; cfg_gyro = 1; launched = 0; cmode = 8'hAD; boot_reads = 0;
    enable = 1;
    wait (ready || dut.state == 2'd3); @(posedge clk);
    check(ready && gpio_fwd, "gyro launch, GPIO forwarding on");
    check(gyr_en && !til_en, "launched with gyr_en only");
    host(0, 8'h64, 16'h0001, r);
    host(0, 8'h63, 16'h000B, r);
    host(0, 8'h62, 16'h0001, r);
    check(gpio_dir == 4'hB && gpio_out == 4'h1, "forwarded GPIO writes");
    host(1, 8'h62, 0, r);
    check(r[2] == 1'b1, "forwarded GPIO read returns cart data");
    check(dut.tilt_count == 0, "no tilt polling in gyro mode");

    // 3. error path: bad status reply -> retry
    enable = 0; repeat (10) @(posedge clk);
    launched = 0; cmode = 0; boot_reads = 0; status_count = 0; status_reply_err = 4;  // 3rd reply (dir_make) is not checked
    enable = 1;
    wait (dut.state == 2'd3);
    check(dut.err == 4'd4, "status error detected (E_STATUS)");
    status_reply_err = 0;
    wait (ready);
    check(dut.retries == 0 && ready, "retry after error succeeds");

    // 4. diagnostics: local registers, raw access, manual launch
    enable = 0; repeat (10) @(posedge clk);
    diag = 1; auto_setup = 0; launched = 0; cmode = 0; boot_reads = 0;
    enable = 1; repeat (10) @(posedge clk);
    host(1, 8'h57, 0, r);
    check(r == 16'hED05, "diag version register");
    host(1, 8'h50, 0, r);
    check(r[15:14] == 2'd0, "diag idle at start");
    host(1, 8'h42, 0, r);
    check(r[7:4] == 4'hA, "raw SYSSTAT read through host channel");
    host(0, 8'h48, 16'h1234, r);   // peek address 01_1234h
    host(0, 8'h49, 16'h0001, r);
    host(1, 8'h4A, 0, r);
    check(r == 16'h1335, "peek read drives A[23:16]");
    host(1, 8'h4A, 0, r);
    check(r == 16'h1334, "peek address increments");
    host(1, 8'h48, 0, r);
    check(r == 16'h1236, "peek address readback");
    host(0, 8'h48, 16'h0047, r);
    host(0, 8'h49, 16'h0000, r);
    host(0, 8'h4A, 16'h00AB, r);
    check(cmode == 8'hAB, "peek write reaches CMODE");
    host(0, 8'h48, 16'h9ABC, r);   // SRAM space E009ABCh
    host(0, 8'h49, 16'h8000, r);
    host(1, 8'h49, 0, r);
    check(r == 16'h8000, "SRAM peek mode readback");
    host(1, 8'h4A, 0, r);
    check(r == 16'h0026, "SRAM peek reads a byte through /CS2");
    host(1, 8'h4A, 0, r);
    check(r == 16'h0027, "SRAM peek increments by one byte");
    begin : sram_ro
        integer w0; w0 = sram_writes;
        host(0, 8'h4A, 16'h0055, r);
        check(sram_writes == w0 && r == 16'h0024,
              "SRAM peek write is done as a read");
    end
    host(0, 8'h48, 16'h1234, r);
    host(0, 8'h49, 16'h0001, r);
    host(1, 8'h4A, 0, r);
    check(r == 16'h1335, "ROM peek again after SRAM mode");
    host(0, 8'h48, 16'h0047, r);
    host(0, 8'h49, 16'h0000, r);
    host(0, 8'h4B, 16'h0102, r);   // 2-clock phases, PHI on
    host(1, 8'h4B, 0, r);
    check(r == 16'h0102, "timing register readback");
    host(0, 8'h48, 16'h0042, r);
    host(1, 8'h4A, 0, r);
    check(r[7:4] == 4'hA, "SYSSTAT read with short phases");
    begin : phi_check
        integer edges; reg last;
        edges = 0; last = phi;
        repeat (200) begin @(posedge clk); if (phi != last) edges = edges + 1; last = phi; end
        check(edges >= 18, "PHI clock runs when enabled");
    end
    host(0, 8'h4B, 16'h0004, r);
    repeat (5) @(posedge clk);
    check(phi == 1'b0, "PHI low when disabled");
    host(0, 8'h57, 16'h0045, r);   // launch, til_en, poll tilt
    host(1, 8'h50, 0, r);
    check(r[15:14] == 2'd1, "diag reports script running");
    host(1, 8'h40, 0, r);
    check(r == 16'hFFFF, "raw access refused while script runs");
    wait (ready);
    wait (tilt_valid);
    host(1, 8'h51, 0, r);
    check(r == 16'h83A5, "diag tilt X register");
    host(0, 8'h57, 16'h0002, r);   // stop
    repeat (200) @(posedge clk);
    check(dut.state == 2'd0, "diag stop returns to idle");

    // 5. no cart: signature timeout
    enable = 0; repeat (10) @(posedge clk);
    diag = 0; auto_setup = 1; boot_reads = 1_000_000; cfg_tilt = 1; cfg_gyro = 0;
    enable = 1;
    wait (dut.state == 2'd3);
    check(dut.err == 4'd1, "missing cart -> E_NOSIG");
    host(1, 8'h62, 0, r);
    check(1, "host access answered in error state");
    wait (dut.gave_up);
    check(dut.retries == 3 && dut.state == 2'd3, "gives up after 3 retries, slot released");

    // 6. cart powered after the bridge started: the lost boot key is sent again
    begin : late_power
        integer n, late, t0;
        for (n = 0; n < 3; n = n + 1) begin
            late = (n == 0) ? 100 : (n == 1) ? 1500 : 5000;      // ms
            enable = 0; repeat (10) @(posedge clk);
            powered = 0; boot1 = 1; launched = 0; cmode = 0; boot_reads = 0; boot_keys = 0;
            enable = 1; t0 = dut.now_ms;
            repeat (late * 100) @(posedge clk);
            powered = 1;
            wait (ready || dut.state == 2'd3); @(posedge clk);
            $display("power %0d ms late: running after %0d ms", late, dut.now_ms - t0);
            check(ready && boot_keys == 1 && dut.now_ms - t0 < late + 3500, "late cart power: launched by the next boot key");
        end
    end

    // 7. relaunch while the cart is still in game mode
    begin : relaunch
        integer t0;
        enable = 0; repeat (10) @(posedge clk);
        launched = 0; boot_keys = 0;
        check(cmode == 8'hAA, "cart in game mode before the relaunch");
        enable = 1; t0 = dut.now_ms;
        wait (ready || dut.state == 2'd3); @(posedge clk);
        $display("relaunch from game mode: running after %0d ms", dut.now_ms - t0);
        check(ready && launched && boot_keys == 1 && dut.now_ms - t0 < 3500, "relaunch from game mode");
    end

    check(bus_conflicts == 0, "no bus contention");
    check(load_writes == 0, "no cart writes while menu.dat loads");
    $display("DONE fails=%0d conflicts=%0d", fails, bus_conflicts);
    $finish;
end

initial begin #4_000_000_000; $display("TIMEOUT"); $finish; end

endmodule
