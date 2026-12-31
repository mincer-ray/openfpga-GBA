// Behavioural EverDrive GBA PRO, shared by the testbenches. Expects ad_bus,
// ahi_bus, cs_n, cs2_n, rd_n, wr_n and the cart_ad/cart_dq drivers around it.
// ---------------- EverDrive model ----------------
integer boot_reads = 40;         // SYSSTAT reads before the MCU is "ready"
reg     strobe = 0;
reg [7:0] cmode = 8'h00;
reg powered = 1;                 // 0: every access is ignored, reads float high
reg boot1 = 1;                   // power-on boot ROM: only the FIFO listens
reg reloading = 0;               // menu.dat being loaded: the bus reads 0000
reg mcu_busy = 0;                // after CMD_RST_EFU: FIFO ignored, registers still answer
integer load_writes = 0;          // writes while menu.dat loads (BOOT1 itself only reads)
integer sram_writes = 0;          // SRAM-space writes other than the tilt latch
integer boot_keys = 0;
reg [15:0] rom_latch;
reg [7:0]  rom_hi;

reg [7:0] rxq [0:63]; integer rx_head = 0, rx_tail = 0;   // cart -> host
reg [7:0] cmdbuf [0:127]; integer cmd_len = 0;            // host -> cart
integer status_reply_err = 0;
integer status_count = 0;
reg launched = 0, til_en = 0, gyr_en = 0;
reg [7:0] cfg [0:63];
integer i;
reg [8*48-1:0] paths [0:3];

reg tilt_armed = 0, tilt_done = 0;
reg [3:0] gpio_dir = 0, gpio_out = 0; reg gpio_rd_en = 0;

function automatic [7:0] cmd_need(input integer n);   // bytes needed for a full frame
    integer need;
    begin
        need = 4;
        if (n >= 4) begin
            case (cmdbuf[2])
            8'h10: need = 4;
            8'h25: need = 5;
            8'hD2: need = (n >= 6) ? 6 + {cmdbuf[5], cmdbuf[4]} : 6;
            8'h86: begin
                if (n < 5) need = 5;
                else case (cmdbuf[4])
                    8'h10, 8'h11: need = 5;
                    8'h12: need = 6;
                    8'h20: need = 5 + 64;
                    8'h21: need = (n >= 8) ? 8 + {cmdbuf[7], cmdbuf[6]} : 8;
                    default: need = 5;
                endcase
            end
            default: need = 4;
            endcase
        end
        cmd_need = need;
    end
endfunction

event rst_efu;
always @(rst_efu) begin
    #100000 boot1 = 1; reloading = 1; launched = 0; cmode = 8'h00;
    rx_head = rx_tail; cmd_len = 0;
    #20000 boot1 = 0; reloading = 0; mcu_busy = 0;
end

task automatic push_rx(input [7:0] b); begin rxq[rx_tail % 64] = b; rx_tail = rx_tail + 1; end endtask

task automatic fifo_write(input [7:0] b);
    integer need, k;
    begin
        // ed_fifo_flush writes zeros before a frame; drop bytes until the key
        if (mcu_busy || !powered) begin
        end else if (cmd_len == 0 && b != 8'h2B) begin
        end else if (cmd_len == 1 && b != 8'hD4) begin
            cmd_len = 0;
        end else begin
            cmdbuf[cmd_len] = b;
            cmd_len = cmd_len + 1;
            need = cmd_need(cmd_len);
            if (cmd_len == need) begin
                if (cmdbuf[3] != (cmdbuf[2] ^ 8'hFF)) $display("ERROR bad cmd complement %h", cmdbuf[2]);
                case (cmdbuf[2])
                8'h10: begin
                    status_count = status_count + 1;
                    push_rx(8'h5A); push_rx(8'h24); push_rx(8'h04);
                    push_rx(status_reply_err == status_count ? 8'h33 : 8'h00);
                end
                8'h86: begin
                    case (cmdbuf[4])
                    8'h20: begin
                        for (k = 0; k < 64; k = k + 1) cfg[k] = cmdbuf[5 + k];
                        til_en = cfg[8'h14]; gyr_en = cfg[8'h18];
                        $display("%t cfg: rom_size=%h til=%0d gyr=%0d sol_sens=%0d", $time,
                                 {cfg[3],cfg[2],cfg[1],cfg[0]}, cfg[8'h14], cfg[8'h18], cfg[8'h20]);
                    end
                    8'h21: begin
                        paths[cmdbuf[5]] = 0;
                        for (k = 0; k < {cmdbuf[7], cmdbuf[6]}; k = k + 1)
                            paths[cmdbuf[5]] = {paths[cmdbuf[5]][8*47-1:0], cmdbuf[8 + k]};
                        $display("%t path[%0d] = %0s", $time, cmdbuf[5], paths[cmdbuf[5]]);
                    end
                    8'h12: begin launched = 1; $display("%t dev_start(%h)", $time, cmdbuf[5]); end
                    default: $display("%t dev scmd %h", $time, cmdbuf[4]);
                    endcase
                end
                8'hD2: $display("%t dir_make len=%0d", $time, {cmdbuf[5], cmdbuf[4]});
                8'h25: begin   // CMD_RST_EFU: the old state answers briefly, then menu.dat reloads
                    boot_keys = boot_keys + 1;
                    $display("%t rst_efu", $time);
                    mcu_busy = 1; rx_head = rx_tail;
                    -> rst_efu;
                end
                default: $display("ERROR unknown cmd %h", cmdbuf[2]);
                endcase
                cmd_len = 0;
            end
        end
    end
endtask

wire regs_on = !boot1 && (cmode != 8'hAA);   // CMOD_GAME locks the registers

// ROM space: address latched on /CS fall, read on /RD fall, write on /WR rise
always @(negedge cs_n) begin rom_latch = ad_bus; rom_hi = ahi_bus; end

always @(negedge rd_n) begin
    if (!cs_n) begin
        cart_ad = 16'hFFFF;
        if (!powered) begin
        end else if (reloading) begin
            cart_ad = 16'h0000;
        end else if (rom_hi == 8'h00 && rom_latch == 16'h0050) begin
            cart_ad = boot1 ? 16'h4F42 : (cmode == 8'hAA) ? 16'h4553 : 16'h5645;   // BO / SE / EV
        end else if (rom_hi != 8'h00) begin
            cart_ad = rom_latch ^ {rom_hi, rom_hi};       // ROM beyond 64K halfwords
        end else if (regs_on && rom_latch == 16'h0042) begin
            if (boot_reads > 0) begin boot_reads = boot_reads - 1; cart_ad = 16'h0000; end
            else begin strobe = ~strobe; cart_ad = {8'h00, 4'hA, strobe, 3'b000}; end
        end else if (regs_on && rom_latch == 16'h0041) begin
            cart_ad = (rx_head == rx_tail) ? 16'h0080 : 16'h0000;
        end else if (regs_on && rom_latch == 16'h0040) begin
            if (rx_head == rx_tail) $display("ERROR fifo underrun");
            cart_ad = {8'h00, rxq[rx_head % 64]}; rx_head = rx_head + 1;
        end else if (!regs_on && gyr_en && gpio_rd_en && rom_latch == 16'h0062) begin
            cart_ad = {12'h000, 4'b0100 & ~gpio_dir};   // gyro data bit high
        end
        #20 cart_ad_en = 1;
    end else if (!cs2_n) begin
        cart_dq = ad_bus[15:8] ^ ad_bus[7:0];          // SRAM-space pattern
        if (launched && til_en && !regs_on) case (ad_bus)
            16'h8200: cart_dq = 8'hA5;
            16'h8300: cart_dq = {tilt_done, 3'b000, 4'h3};
            16'h8400: cart_dq = 8'h9B;
            16'h8500: cart_dq = 8'h03;
        endcase
        #20 cart_dq_en = 1;
    end
end
always @(posedge rd_n) begin cart_ad_en = 0; cart_dq_en = 0; end

always @(posedge wr_n) begin
    if (!cs_n && reloading) load_writes = load_writes + 1;
    if (!cs_n) begin
        if (rom_hi == 8'h00 && rom_latch == 16'h0047) begin if (!boot1 && powered) cmode = ad_bus[7:0]; end
        else if ((regs_on || boot1) && rom_latch == 16'h0040) fifo_write(ad_bus[7:0]);
        else if (!regs_on && rom_latch == 16'h0063) gpio_dir = ad_bus[3:0];
        else if (!regs_on && rom_latch == 16'h0064) gpio_rd_en = ad_bus[0];
        else if (!regs_on && rom_latch == 16'h0062) gpio_out = ad_bus[3:0];
    end else if (!cs2_n) begin
        if (ad_bus != 16'h8000 && ad_bus != 16'h8100) sram_writes = sram_writes + 1;
        if (ad_bus == 16'h8000 && ahi_bus == 8'h55) begin tilt_armed = 1; tilt_done = 0; end
        if (ad_bus == 16'h8100 && ahi_bus == 8'hAA && tilt_armed) begin
            tilt_armed = 0;
            fork begin #1000 tilt_done = 1; end join_none
        end
    end
end

