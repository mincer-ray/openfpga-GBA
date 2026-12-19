// MIT License

// Copyright (c) 2022 Adam Gastineau

// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:

// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//
////////////////////////////////////////////////////////////////////////////////

// A very simple audio i2s bridge to APF, based on their example code
module sound_i2s #(
    parameter CHANNEL_WIDTH = 16,
    parameter SIGNED_INPUT  = 0
) (
    input wire audio_sclk,

    // Left and right audio channels
    input wire [CHANNEL_WIDTH - 1:0] audio_l,
    input wire [CHANNEL_WIDTH - 1:0] audio_r,

    output reg audio_lrck,
    output reg audio_dac
);
  // Keep the frame coherent across the two channel slots. APF uses
  // LRCK high for right. I2S shifts the MSB one clock after an LRCK edge.
  localparam PAD = 16 - CHANNEL_WIDTH;
  localparam [15:0] SIGN_MASK = SIGNED_INPUT ? 16'h0000 : 16'h8000;
  wire [15:0] left  = {audio_l, {PAD{1'b0}}} ^ SIGN_MASK;
  wire [15:0] right = {audio_r, {PAD{1'b0}}} ^ SIGN_MASK;
  reg [31:0] audgen_sampshift = 0;
  reg [4:0] audio_lrck_cnt = 0;

  initial begin
    audio_lrck = 0;
    audio_dac = 0;
  end

  always @(posedge audio_sclk) begin
    // The next channel's sign bit stays in the shifter during padding.
    audio_dac <= audio_lrck_cnt < 16 ? audgen_sampshift[31] : 1'b0;
    audio_lrck_cnt <= audio_lrck_cnt + 1'b1;
    if (audio_lrck_cnt == 31) begin
      audio_lrck <= ~audio_lrck;
      if (!audio_lrck) audgen_sampshift <= {right, left};
    end else if (audio_lrck_cnt < 16) begin
      audgen_sampshift <= {audgen_sampshift[30:0], 1'b0};
    end
  end

  initial begin
    // Verify parameters
    if (CHANNEL_WIDTH < 1 || CHANNEL_WIDTH > 16) begin
      $error("CHANNEL_WIDTH must be between 1 and 16. Received %d", CHANNEL_WIDTH);
    end

    if (SIGNED_INPUT != 0 && SIGNED_INPUT != 1) begin
      $error("SIGNED_INPUT must be 0 or 1. Received %d", SIGNED_INPUT);
    end
  end
endmodule
