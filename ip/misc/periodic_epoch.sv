// SPDX-License-Identifier: MIT
// Recover the millisecond epoch from a synchronized 50 MHz reference strobe.
// Only the first rising edge sets the phase at integral target rates. The
// capture counter and both timestamp FIFOs are independent of this generator.
module periodic_epoch (
  input wire clk, reset,
  input wire level,
  input wire [3:1] qualifiers,
  output wire [3:0] tick
);
  logic level_d;
  wire rise = level && !level_d;
  wire fall = !level && level_d;

  // The reference strobe is high for 8192 crystal clocks. Classify the
  // ratio, not the event period: the nearest other legal integer PLL
  // setting differs by over 90 core clocks in this window. Round to bins
  // of 32 clocks to avoid sensitivity to either synchronizer edge.
  logic [16:0] high_count;
  wire [16:0] rounded = high_count + 17'd16;
  logic [17:0] rate;
  always_comb begin
    case (rounded[16:5])
      12'd512: rate = 18'd100000;
      12'd640: rate = 18'd125000;
      12'd768: rate = 18'd150000;
      default: rate = '0;
    endcase
  end

  logic [17:0] period, age;
  logic [3:0] ones, tens, hundreds;
  wire local_time = period != 0;
  wire ms = local_time ? (age == period) : rise;
  wire ten = ones == 9;
  wire hundred = ten && tens == 9;
  wire second = hundred && hundreds == 9;
  wire [3:1] mask = local_time ? {second, hundred, ten} : qualifiers;
  assign tick = {4{ms}} & {mask, 1'b1};

  always_ff @(posedge clk) begin
    if (reset) begin
      level_d <= 1'b0;
      high_count <= '0;
      period <= '0;
      age <= '0;
      ones <= '0;
      tens <= '0;
      hundreds <= '0;
    end else begin
      level_d <= level;
      high_count <= level ? high_count + 1'b1 : '0;
      // Both domains reset on loss of PLL lock. Also leave local mode if
      // the observed frequency changes without a lock interruption.
      if (fall)
        period <= local_time && rate != period ? '0 : rate;
      age <= ms ? 18'd1 : age + 1'b1;
      if (ms) begin
        ones <= ten ? '0 : ones + 1'b1;
        if (ten)
          tens <= hundred ? '0 : tens + 1'b1;
        if (hundred)
          hundreds <= second ? '0 : hundreds + 1'b1;
      end
    end
  end
endmodule
