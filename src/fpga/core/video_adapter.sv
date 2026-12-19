// video_adapter.sv - GBA framebuffer + raster scan generator for Analogue Pocket
//
// The GBA GPU writes a 240x160 image in scanline order, starting at address 0.
// This module stores those writes in BRAM and reads them out in raster scan order
// with proper sync timing for the Pocket's scaler (Aristotle).
//
// Clocking:
//   clk_sys (native or 2x) - GPU framebuffer writes
//   clk_vid (~8.39 MHz)   - Raster scan, video output (= video_rgb_clock)
//
// The raster scan advances on vid_ce pulses (clk_vid/2 = 4.194304 MHz = exact
// GBA dot clock). video_skip gates the scaler to only process vid_ce cycles,
// so it sees exactly 240 active pixels per line.
//
// Timing:  308 dots/line (240 active + 68 blank)
//          228 lines/frame (160 active + 68 blank)
//          Frame rate: 4,194,304 / (308 x 228) = 59.7275 Hz

module video_adapter (
    input  wire        clk_sys,       // Selected GBA execution clock
    input  wire        clk_vid,       // ~8.39 MHz - video output domain
    input  wire        reset,         // Active high - hold until PLL locked
    input  wire        fast_forward,  // Actual execution clock selection
    output reg         defer_fast = 0, // Native frame could overtake scanout at 2x
    input  wire [9:0]  cart_video,    // loading, error, 128 KiB page
    input  wire        game_sleep,    // GBA STOP, synchronized to clk_vid

    // GBA GPU framebuffer write interface (clk_sys domain)
    input  wire [15:0] pixel_addr,    // 0-38399 (linear: row*240 + col)
    input  wire [17:0] pixel_data,    // {R[5:0], G[5:0], B[5:0]}
    input  wire        pixel_we,

    // Video output to APF scaler (clk_vid domain)
    output reg  [23:0] video_rgb,
    output reg         video_de,
    output reg         video_vs,
    output reg         video_hs,
    output reg         video_skip
);

    // === Raster Scan Timing Parameters ===
    localparam int H_ACTIVE = 240;
    localparam int H_FP     = 10;
    localparam int H_SYNC   = 20;
    localparam int H_BP     = 38;
    localparam int H_TOTAL  = H_ACTIVE + H_FP + H_SYNC + H_BP;

    localparam int V_ACTIVE = 160;
    localparam int V_FP     = 5;
    localparam int V_SYNC   = 5;
    localparam int V_BP     = 58;
    localparam int V_TOTAL  = V_ACTIVE + V_FP + V_SYNC + V_BP;

    localparam int FB_PIXELS = H_ACTIVE * V_ACTIVE;

    // === Framebuffer (dual-clock BRAM) ===
    // 38,400 x 18-bit ~ 86 KB
    // Port A (clk_sys): GPU writes one selected frame at a time
    // Port B (clk_vid): Raster scan reads linearly
    reg [17:0] framebuffer [0:FB_PIXELS - 1];

    // === Video Clock Enable (clk_vid / 2 = GBA dot clock) ===
    reg vid_ce;
    always @(posedge clk_vid) begin
        if (reset)
            vid_ce <= 0;
        else
            vid_ce <= ~vid_ce;
    end

    // === Raster Scan Counters (clk_vid domain, advance on vid_ce) ===
    reg [8:0] h_count;  // 0 to 307
    reg [7:0] v_count;  // 0 to 227

    always @(posedge clk_vid) begin
        if (reset) begin
            h_count <= 0;
            v_count <= 0;
        end else if (vid_ce) begin
            if (h_count == H_TOTAL - 1) begin
                h_count <= 0;
                if (v_count == V_TOTAL - 1)
                    v_count <= 0;
                else
                    v_count <= v_count + 1'b1;
            end else begin
                h_count <= h_count + 1'b1;
            end
        end
    end

    // At 2x, GPU frames start 114 display lines apart. Writing row y
    // takes place near display line start + y/2. Start after line 80
    // to stay behind this scan, and before 228 to beat the next one.
    // Center a half-period window in that interval: [97,211), leaving
    // 17 lines of margin on either side. Only cross registered bits.
    localparam int FF_FIRST = V_ACTIVE / 2 + (V_TOTAL - V_ACTIVE) / 4;
    localparam int FF_END   = FF_FIRST + V_TOTAL / 2;
    // At 1x both sides repeat every 1232 clocks. If the first write
    // lands during row zero, the GPU can catch the reader on every row,
    // indefinitely. Include 16 dots before it for synchronizer latency.
    reg ff_window = 0, near_scan = 0;
    always @(posedge clk_vid) begin
        ff_window <= !reset && v_count >= FF_FIRST && v_count < FF_END;
        near_scan <= !reset && (v_count == 0 ||
                     (v_count == V_TOTAL - 1 && h_count >= H_TOTAL - 16));
    end

    wire window_sys, fast_sys, near_scan_sys;
    synch_3 window_sync (.i(ff_window), .o(window_sys), .clk(clk_sys));
    synch_3 fast_sync (.i(fast_forward), .o(fast_sys), .clk(clk_sys));
    synch_3 scan_sync (.i(near_scan), .o(near_scan_sys), .clk(clk_sys));

    // Decide on the first actual pixel, including it in the decision.
    // VBlank can precede the final pixels exiting the shader. Neither a
    // speed change nor a window edge should truncate a frame in flight.
    reg write_frame = 1, delay_frame = 0;
    wire first_pixel = pixel_addr == 0;
    wire accept_frame = !fast_sys || window_sys;
    wire accept_pixel = pixel_we && (first_pixel ? accept_frame : write_frame);
    wire delay_pixel = first_pixel ? !fast_sys && near_scan_sys : delay_frame;

    // Buffer only the colliding native frame, one 240-clock burst at a
    // time. The reader needs 4 clocks per dot, so the last write must
    // trail the start of its burst by > 3*239 + 16*4 clocks. Waiting
    // 896 leaves room to drain the row before the next burst at 1232.
    // Keep the guest, link port and video raster running at normal speed.
    localparam [9:0] LINE_DELAY = 10'd896;
    reg [33:0] line_ram [0:255];
    reg [7:0] head = 0, tail = 0;
    reg [9:0] line_wait = 0;
    reg [33:0] line_pixel;
    reg line_valid = 0;
    wire enqueue = accept_pixel && delay_pixel;
    wire drain = head != tail && line_wait == 0;

    always @(posedge clk_sys) begin
        if (enqueue)
            line_ram[tail] <= {pixel_addr, pixel_data};
        line_pixel <= line_ram[head];
        if (reset) begin
            head <= 0;
            tail <= 0;
            line_wait <= 0;
            line_valid <= 0;
        end else begin
            if (enqueue)
                tail <= tail + 1'b1;
            if (enqueue && head == tail)
                line_wait <= LINE_DELAY - 1'b1;
            else if (line_wait != 0)
                line_wait <= line_wait - 1'b1;
            line_valid <= drain;
            if (drain)
                head <= head + 1'b1;
        end
    end

    wire commit = line_valid || (accept_pixel && !delay_pixel);
    wire [15:0] write_addr = line_valid ? line_pixel[33:18] : pixel_addr;
    wire [17:0] write_data = line_valid ? line_pixel[17:0] : pixel_data;

    // A native frame starting outside the safe window could overtake
    // the scan if sped up partway through. Finish just those frames at
    // 1x through the final framebuffer write, including a buffered row.
    // This never holds a 2x frame or delays a return to native.
    always @(posedge clk_sys) begin
        if (reset) begin
            defer_fast <= 0;
            write_frame <= 1;
            delay_frame <= 0;
        end else if (pixel_we && first_pixel) begin
            defer_fast <= !fast_sys && !window_sys;
            write_frame <= accept_frame;
            delay_frame <= delay_pixel;
        end else if (commit && write_addr == FB_PIXELS - 1)
            defer_fast <= 0;

        if (commit)
            framebuffer[write_addr] <= write_data;
    end

    // === Active Area & Sync Region Detection ===
    wire active    = (h_count < H_ACTIVE) && (v_count < V_ACTIVE);
    wire hs_region = (h_count >= H_ACTIVE + H_FP) &&
                     (h_count <  H_ACTIVE + H_FP + H_SYNC);
    wire vs_region = (v_count >= V_ACTIVE + V_FP) &&
                     (v_count <  V_ACTIVE + V_FP + V_SYNC);

    // === Port B: Framebuffer Read (clk_vid domain) ===
    wire [15:0] read_addr = v_count * 16'd240 + {7'd0, h_count};

    reg [17:0] pixel_read;
    always @(posedge clk_vid) begin
        if (active)
            pixel_read <= framebuffer[read_addr];
    end

    // === Color Expansion: 6-bit -> 8-bit ===
    // Replicate top 2 bits into bottom 2 for full [0..255] range
    wire [7:0] r8 = {pixel_read[17:12], pixel_read[17:16]};
    wire [7:0] g8 = {pixel_read[11:6],  pixel_read[11:10]};
    wire [7:0] b8 = {pixel_read[5:0],   pixel_read[5:4]};

    // === Output Pipeline (2-stage, clk_vid domain) ===

    reg active_d1;
    reg [1:0] hs_pipe;
    reg [1:0] vs_pipe;

    always @(posedge clk_vid) begin
        if (reset) begin
            active_d1 <= 0;
            hs_pipe   <= 2'b00;
            vs_pipe   <= 2'b00;
        end else begin
            active_d1 <= active;
            hs_pipe   <= {hs_pipe[0], hs_region};
            vs_pipe   <= {vs_pipe[0], vs_region};
        end
    end

    // Round 100 * page / 256 to the nearest percent. The last page
    // displays 100% until the loader hands off to the game.
    wire [12:0] scaled_page = cart_video[7:0] * 13'd25 + 13'd32;
    reg [9:0] cart_prev;
    reg loading, load_error;
    reg [6:0] percent;
    always @(posedge clk_vid) begin
        cart_prev <= cart_video;
        if (reset) begin
            loading <= 0;
            load_error <= 0;
            percent <= 0;
        end else if (v_count >= V_ACTIVE && cart_video == cart_prev) begin
            // Require two matching samples of the synchronized bus and
            // keep the entire label stable throughout the visible frame.
            {loading, load_error} <= cart_video[9:8];
            percent <= scaled_page[12:6];
        end
    end

    // Four 8x8 cells at 2x scale. Shift the row by half a cell for each
    // hidden leading digit so the visible number and % stay centered.
    wire [8:0] text_x = h_count - (percent == 100 ? 9'd88 : percent >= 10 ? 9'd80 : 9'd72);
    wire [7:0] text_y = v_count - 8'd72;
    wire [6:0] digits = percent == 100 ? 7'd0 : percent;
    wire [6:0] tens = digits / 7'd10;
    wire [6:0] ones = digits % 7'd10;
    localparam [3:0] PERCENT_SIGN = 10, BLANK = 11;
    reg [3:0] symbol;
    always @* begin
        case (text_x[5:4])
            0: symbol = percent == 100 ? 4'd1 : BLANK;
            1: symbol = percent >= 10 ? tens[3:0] : BLANK;
            2: symbol = ones[3:0];
            3: symbol = PERCENT_SIGN;
        endcase
    end

    // One byte per row, top left pixel at bit 63.
    reg [63:0] glyph;
    always @* begin
        case (symbol)
            0: glyph = 64'h3c6666666666663c;
            1: glyph = 64'h183818181818187e;
            2: glyph = 64'h3c66060c1830607e;
            3: glyph = 64'h3c66061c0606663c;
            4: glyph = 64'h060e1e36667e0606;
            5: glyph = 64'h7e60607c0606663c;
            6: glyph = 64'h1c30607c6666663c;
            7: glyph = 64'h7e66060c18181818;
            8: glyph = 64'h3c66663c6666663c;
            9: glyph = 64'h3c6666663e060c38;
            PERCENT_SIGN: glyph = 64'h66660c1818306666;
            default: glyph = 0;
        endcase
    end

    reg [23:0] loading_pixel;
    always @(posedge clk_vid) begin
        if (text_x < 64 && text_y < 16 && glyph[63 - {text_y[3:1], text_x[3:1]}])
            loading_pixel <= load_error ? 24'hff4040 : 24'h40e880;
        else
            loading_pixel <= 24'h080e14;
    end

    // Stage 2: output registers with sync edge detection
    always @(posedge clk_vid) begin
        if (reset) begin
            video_rgb  <= 24'd0;
            video_de   <= 1'b0;
            video_hs   <= 1'b0;
            video_vs   <= 1'b0;
            video_skip <= 1'b0;
        end else begin
            // STOP suspends framebuffer writes. Blank scanout while keeping
            // the scaler locked and the last frame intact for wake.
            video_rgb  <= !active_d1 ? 24'd0 : loading ? loading_pixel :
                          game_sleep ? 24'd0 : {r8, g8, b8};
            video_de   <= active_d1;
            video_hs   <= hs_pipe[0] & ~hs_pipe[1];
            video_vs   <= vs_pipe[0] & ~vs_pipe[1];
            video_skip <= ~vid_ce;
        end
    end

endmodule
