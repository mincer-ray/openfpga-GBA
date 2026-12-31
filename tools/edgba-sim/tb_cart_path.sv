`timescale 1ns/1ps
// Guest bus accesses through the core's real cart service path, the clock
// crossing and edgba_bridge to the EverDrive model. +ff runs it at 2x speed.
module tb;

// 100.66 MHz service clock. The execution clock divides it by 6, or by 3 in
// fast forward. Both change in one step, like the coincident PLL edges.
reg clk_sys = 0, clk1x = 0, ff = 0;
integer half;
initial begin ff = $test$plusargs("ff"); half = ff ? 2 : 5; end   // both rise on the first edge
always begin
    #4.967 clk_sys = ~clk_sys;
    half = half + 1;
    if (half >= (ff ? 3 : 6)) begin half = 0; clk1x = ~clk1x; end
end
reg clk = 0;
always #6.734 clk = ~clk;                    // 74.25 MHz bridge clock

reg reset = 1, special = 0, tilt = 0, save_loaded = 0, slot_live = 0, window = 0;
reg ena = 0, w32 = 0, rnw = 1; reg [27:0] addr = 0; reg [15:0] wdata = 0;
wire done; wire [31:0] rdata;
wire sreq, srnw, sdone; wire [7:0] saddr; wire [15:0] swdata, srdata;
wire [26:0] sd_adr; wire sd_rnw, sd_ena, sd_cancel; reg [31:0] sd_dout = 0; reg sd_d16 = 0, sd_d32 = 0;
wire slot_req; reg slot_done = 0;
wire rumble;
reg enable = 0, auto_setup = 1, cfg_tilt = 0, cfg_gyro = 0, diag = 0;
wire gpio_fwd; reg [2:0] fwd_s = 0; always @(posedge clk_sys) fwd_s <= {fwd_s[1:0], gpio_fwd};
wire tv, tu, tv_s; wire [11:0] tx, ty, tx_s, ty_s;

cart_path path (
    .clk1x(clk1x), .clk6x(clk_sys), .reset(reset), .ff_select(ff), .specialmodule(special), .tilt(tilt),
    .SaveDataLoaded(save_loaded), .cart_ena(ena), .cart_32(w32), .cart_rnw(rnw), .cart_addr(addr),
    .cart_writedata(wdata), .cart_done(done), .cart_readdata(rdata), .slot_live(slot_live),
    .slot_req(slot_req), .slot_done(slot_done), .slot_rdata(32'hCAFE1234),
    .sensor_gpio(fwd_s[2]), .sensor_window(window), .sensor_req(sreq), .sensor_rnw(srnw),
    .sensor_addr(saddr), .sensor_wdata(swdata), .sensor_done(sdone), .sensor_rdata(srdata),
    .tilt_x(tv_s ? tx_s : 12'h3A0), .tilt_y(tv_s ? ty_s : 12'h3A0),
    .sdram_Adr(sd_adr), .sdram_rnw(sd_rnw), .sdram_ena(sd_ena), .sdram_cancel(sd_cancel),
    .sdram_Dout(sd_dout), .sdram_done16(sd_d16), .sdram_done32(sd_d32), .rumble(rumble));

// ---- SDRAM: ROM halfword at byte offset a reads rom_hw(a); saves read FFh ----
function automatic [15:0] rom_hw(input [26:0] a); rom_hw = a[16:1] ^ 16'h5A00; endfunction
integer sd_writes = 0; reg [3:0] sd_cnt = 0; reg [26:0] sd_a;
always @(posedge clk_sys) begin
    sd_d16 <= 0; sd_d32 <= 0;
    if (sd_ena) begin
        sd_a <= sd_adr; sd_cnt <= 8;
        if (!sd_rnw) sd_writes = sd_writes + 1;
    end else if (sd_cancel) sd_cnt <= 0;
    else if (sd_cnt != 0) begin
        sd_cnt <= sd_cnt - 1;
        if (sd_cnt == 2) begin
            sd_dout <= sd_a >= 27'h80000 ? {rom_hw(sd_a + 2), rom_hw(sd_a)} : 32'h00FF00FF; sd_d16 <= 1;
        end
        if (sd_cnt == 1) sd_d32 <= 1;
    end
end
integer slot_reqs = 0, sensor_reqs = 0; reg [3:0] sl = 0;
always @(posedge clk_sys) begin
    slot_done <= 0;
    if (slot_req) begin slot_reqs = slot_reqs + 1; sl <= 9; end
    else if (sl != 0) begin sl <= sl - 1; slot_done <= sl == 1; end
    if (sreq) sensor_reqs = sensor_reqs + 1;
end

// ---- bridge and cart bus ----
wire hreq, hrnw, hack; wire [7:0] haddr; wire [15:0] hwdata, hrdata;
edgba_host_cdc cdc (
    .clk_sys(clk_sys), .sys_req(sreq), .sys_rnw(srnw), .sys_addr(saddr), .sys_wdata(swdata),
    .sys_done(sdone), .sys_rdata(srdata), .clk_br(clk), .host_req(hreq), .host_rnw(hrnw),
    .host_addr(haddr), .host_wdata(hwdata), .host_ack(hack), .host_rdata(hrdata));
edgba_tilt_cdc tcdc (.clk_br(clk), .update(tu), .valid(tv), .x(tx), .y(ty),
    .clk_dst(clk_sys), .valid_s(tv_s), .x_s(tx_s), .y_s(ty_s));
wire [15:0] ad_out; wire ad_oe; wire [7:0] ahi_out; wire ahi_oe; wire cs_n, rd_n, wr_n, cs2_n, phi;
reg [15:0] cart_ad; reg cart_ad_en = 0; reg [7:0] cart_dq; reg cart_dq_en = 0;
wire [15:0] ad_bus  = ad_oe  ? ad_out  : (cart_ad_en ? cart_ad : 16'hzzzz);
wire [7:0]  ahi_bus = ahi_oe ? ahi_out : (cart_dq_en ? cart_dq : 8'hzz);
wire ready;
edgba_bridge #(.CLK_HZ(100_000), .T(4)) dut (
    .clk(clk), .enable(enable), .auto_setup(auto_setup), .cfg_tilt(cfg_tilt), .cfg_gyro(cfg_gyro),
    .diag(diag), .host_req(hreq), .host_rnw(hrnw), .host_addr(haddr), .host_wdata(hwdata),
    .host_ack(hack), .host_rdata(hrdata), .ready(ready), .gave_up(), .gpio_fwd(gpio_fwd),
    .tilt_x(tx), .tilt_y(ty), .tilt_valid(tv), .tilt_update(tu), .ad_out(ad_out), .ad_oe(ad_oe),
    .ad_in(ad_bus), .ahi_out(ahi_out), .ahi_oe(ahi_oe), .ahi_in(ahi_bus), .cs_n(cs_n),
    .rd_n(rd_n), .wr_n(wr_n), .cs2_n(cs2_n), .phi(phi));
`include "everdrive_model.svh"

// ---- guest ----
integer fails = 0, n;
task check(input cond, input [8*72-1:0] msg); begin
    if (cond !== 1'b1) begin fails = fails + 1; $display("FAIL: %0s", msg); end else $display("ok: %0s", msg);
end endtask
task automatic acc(input r, input [27:0] a, input [15:0] d, output [15:0] q);
    integer t;
    begin
        @(posedge clk1x); ena <= 1; rnw <= r; addr <= a; wdata <= d;
        @(posedge clk1x); ena <= 0; t = 0;
        @(posedge clk1x);
        while (!done && t < 4000) begin @(posedge clk1x); t = t + 1; end
        if (t >= 4000) begin fails = fails + 1; $display("FAIL: guest access %h hangs", a); end
        q = a[1] ? rdata[31:16] : rdata[15:0];
    end
endtask
task automatic rd(input [27:0] a, output [15:0] q); acc(1, a, 0, q); endtask
task automatic wr(input [27:0] a, input [15:0] d); reg [15:0] q; acc(0, a, d, q); endtask
task automatic rom_ok(input [8*72-1:0] msg);
    reg [15:0] q; reg ok; integer k;
    begin ok = 1;
        for (k = 0; k < 24; k = k + 1) begin rd(28'h8000400 + 2 * k, q); if (q !== rom_hw(27'h400 + 2 * k)) ok = 0; end
        check(ok, msg);
    end
endtask
task automatic restart; begin
    enable = 0; repeat (20) @(posedge clk); reset = 1; repeat (20) @(posedge clk1x); reset = 0; repeat (4) @(posedge clk1x);
end endtask

reg [15:0] q, q2;
initial begin
    @(posedge clk1x); reset = 1; repeat (10) @(posedge clk1x);
    $display("==== %0s speed ====", ff ? "2x" : "1x"); repeat (10) @(posedge clk1x);
    {special, tilt, save_loaded, window, diag, cfg_tilt, cfg_gyro} = 0; auto_setup = 1;

    // ordinary SD game: nothing reaches the cart
    restart; n = sensor_reqs;
    rom_ok("plain game: ROM reads");
    wr(28'h80000C4, 1); rd(28'h80000C4, q); check(q === rom_hw(27'hC4), "plain game: GPIO address reads ROM");
    wr(28'h80000AE, 16'h4544); rd(28'h80000AE, q); check(q === rom_hw(27'hAE), "plain game: window cannot be armed");
    rd(28'hE000000, q); check(q === 16'hFFFF, "plain game: blank save reads FF");
    check(sensor_reqs == n, "plain game: no sensor requests");

    // tilt game with a brand-new save
    tilt = 1; cfg_tilt = 1; restart;
    rd(28'hE008300, q); check(q[7:0] === 8'h83, "tilt: ready flag and centre before launch");
    enable = 1; wait (tv_s); repeat (10) @(posedge clk1x);
    n = sd_writes;
    wr(28'hE008000, 8'h55); wr(28'hE008100, 8'hAA);
    rd(28'hE008200, q); rd(28'hE008300, q2); check(q[7:0] === 8'hA5 && q2[7:0] === 8'h83, "tilt: X reaches the game without a save file");
    rd(28'hE008400, q); rd(28'hE008500, q2); check(q[7:0] === 8'h9B && q2[3:0] === 4'h3, "tilt: Y reaches the game");
    check(sd_writes == n, "tilt: sensor latch does not touch the save");
    rom_ok("tilt: ROM reads");

    // gyro game
    tilt = 0; cfg_tilt = 0; special = 1; cfg_gyro = 1; restart;
    wr(28'h80000C8, 1); rd(28'h80000C8, q); check(q === 16'h0001, "gyro: local GPIO port before launch");
    enable = 1; wait (fwd_s[2]); repeat (10) @(posedge clk1x);
    wr(28'h80000C8, 16'h0001); wr(28'h80000C6, 16'h000B); wr(28'h80000C4, 16'h0009);
    check(gpio_rd_en && gpio_dir == 4'hB && gpio_out == 4'h9, "gyro: GPIO writes reach the cart");
    check(rumble, "gyro: rumble still follows GPIO3");
    rd(28'h80000C4, q); check(q === 16'h0004, "gyro: data bit comes from the cart");
    rom_ok("gyro: ROM reads");
    wr(28'h80000C8, 16'h0000); rd(28'h80000C4, q); check(q === rom_hw(27'hC4), "gyro: ROM data when port reads are off");
    n = sensor_reqs; wr(28'h80000AE, 16'h4544); rd(28'h80000AE, q);
    check(sensor_reqs == n && q === rom_hw(27'hAE), "gyro: window stays closed");

    // diagnostic ROM
    cfg_gyro = 0; diag = 1; auto_setup = 0; window = 1; restart;
    rd(28'h80000AE, q); check(q === rom_hw(27'hAE), "diag: header is ROM before arming");
    wr(28'h80000AE, 16'h4545); rd(28'h80000AE, q); check(q === rom_hw(27'hAE), "diag: wrong key does not arm");
    wr(28'h80000AE, 16'h4544); rd(28'h80000AE, q); check(q === 16'hFFFF, "diag: bridge off reads FFFF");
    enable = 1; repeat (10) @(posedge clk);
    rd(28'h80000AE, q); check(q === 16'hED05, "diag: bridge version");
    wr(28'h8000090, 16'h9ABC); wr(28'h8000092, 16'h8000); rd(28'h8000090, q); rd(28'h8000092, q2);
    check(q === 16'h9ABC && q2 === 16'h8000, "diag: 16-bit register writes");
    rd(28'h8000094, q); rd(28'h8000094, q2); check(q === 16'h0026 && q2 === 16'h0027, "diag: repeated peeks are not cached");
    rd(28'h80000B0, q); check(q === rom_hw(27'hB0), "diag: ROM resumes after the window");
    rom_ok("diag: ROM reads");
    reset = 1; repeat (20) @(posedge clk1x); reset = 0; repeat (4) @(posedge clk1x);
    rd(28'h80000AE, q); check(q === rom_hw(27'hAE), "diag: core reset closes the window");

    // reset in the middle of a cart access, then a fresh one
    wr(28'h80000AE, 16'h4544); n = sensor_reqs;
    @(posedge clk1x); ena <= 1; rnw <= 1; addr <= 28'h8000084; @(posedge clk1x); ena <= 0;
    wait (sensor_reqs != n); reset = 1; repeat (4) @(posedge clk1x); reset = 0; repeat (4) @(posedge clk1x);
    wr(28'h80000AE, 16'h4544); rd(28'h80000AE, q); check(q === 16'hED05, "diag: reset during an access leaves no stale reply");

    // Play Cartridge: the stock sequencer handles everything
    window = 0; diag = 0; tilt = 1; enable = 0; slot_live = 1; restart; n = sensor_reqs;
    rd(28'h80000C4, q); rd(28'hE008200, q2);
    check(q === 16'h1234 && q2 === 16'h1234 && sensor_reqs == n, "Play Cartridge: GPIO and tilt use the stock slot path");
    slot_live = 0;
  check(skew == 0, "testbench clocks aligned");
  check(bus_conflicts == 0, "no bus contention");
  $display("DONE fails=%0d", fails); $finish;
end
// every execution edge must coincide with a service edge
integer skew = 0; realtime t_sys;
always @(posedge clk_sys) t_sys = $realtime;
always @(posedge clk1x) #0 if ($realtime != t_sys) skew = skew + 1;
integer bus_conflicts = 0;
always @(posedge clk) if ((ad_oe && cart_ad_en) || (ahi_oe && cart_dq_en)) bus_conflicts = bus_conflicts + 1;
initial begin #8_000_000; $display("TIMEOUT state=%0d err=%0d pc=%0d retries=%0d", dut.state, dut.err, dut.err_pc, dut.retries); $finish; end
endmodule
