// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

`default_nettype none // turn off implicit data types

// Lag-based autocorrelation counter for one selected channel.
//
// This block keeps a short history of previous samples and counts, for each lag `tau`,
// how often the current sample matches the sample seen `tau` valid cycles earlier.
// Address 0 exposes the total number of valid samples, while higher addresses expose the
// per-lag match accumulators.
//
// As with the other counter instruments, accumulation happens in `d_clk` and a latched
// snapshot is exposed to software through `counter_if.sv`.

module autocorrelation
#(
  parameter length = 7,     // size of the shift register
  parameter width_addr = 3, // width of the address bus for readout, $clog2(length+1)
  parameter width_bus = 32,
  parameter width_ctr = 64
)(
  input wire clk,
  input wire clk_reset,
  input wire d_clk,
  input wire d_cdc_reset,
  input wire reset,
  input wire d,
  input wire valid,
  input wire latch,
  input wire high_low,
  input wire [width_addr-1:0] addr,
  output logic [width_bus-1:0] result
);

logic [width_ctr-1:0] ctr;              // total number of valid samples
logic [width_ctr-1:0] ctr_r;            // registered version of ctr
logic [width_ctr-1:0] acc   [1:length]; // accumulator for x[i] x[i+tau]
logic [width_ctr-1:0] acc_r [1:length]; // registered version of acc
logic [length:0] array;                 // shift register

always_ff @(posedge d_clk) begin
  if (reset) begin
    ctr <= 0;
    array <= '0;
  end else if (valid) begin
    ctr <= ctr+1;
    array <= { array[length-1:0], d }; // shift in the newest sample from the LSB side
  end
end

// Register the result of the channel mux and lag comparison before the
// carry chain, forwarding that event into the current snapshot.
(* preserve *) logic [length:1] match_q;
logic [width_ctr-1:0] base [1:length];
genvar lag;
generate
  for (lag = 1; lag <= length; lag = lag + 1) begin : count_lag
    assign acc[lag] = base[lag] + width_ctr'(match_q[lag]);
  end
endgenerate

integer i;
always_ff @(posedge d_clk) begin
  if (reset) begin
    match_q <= '0;
    for (i = 1; i <= length; i++)
      base[i] <= '0;
  end else begin
    // For lag `i`, compare the current sample with the sample stored `i` valid cycles ago.
    for (i = 1; i <= length; i++) begin
      match_q[i] <= valid && ctr >= i && d == array[i-1];
      base[i] <= acc[i];
    end
  end
end

localparam int SNAPSHOT_W = (length+1)*width_ctr;
logic [SNAPSHOT_W-1:0] snapshot_d;
logic [SNAPSHOT_W-1:0] snapshot_clk;

integer pack_i;
always_comb begin
  snapshot_d[0 +: width_ctr] = ctr;
  ctr_r = snapshot_clk[0 +: width_ctr];
  for (pack_i = 1; pack_i <= length; pack_i++) begin
    snapshot_d[pack_i*width_ctr +: width_ctr] = acc[pack_i];
    acc_r[pack_i] = snapshot_clk[pack_i*width_ctr +: width_ctr];
  end
end

cdc_bus_update #(
  .WIDTH(SNAPSHOT_W),
  .BANKED(1'b1),
  .RESET_VALUE('0)
) snapshot_cdc (
  .src_clk(d_clk),
  .src_reset(d_cdc_reset),
  .src_data(snapshot_d),
  .src_update(latch),
  .src_busy(),
  .dst_clk(clk),
  .dst_reset(clk_reset),
  .dst_accept(1'b1),
  .dst_data(snapshot_clk),
  .dst_valid(),
  .dst_pending()
);

logic [width_ctr-1:0] v;

always_comb
  v = (addr == 0 ? ctr_r : acc_r[addr]);

always_ff @(posedge clk) begin
  if (clk_reset)
    result <= '0;
  else
    result <= (high_low ? v[2*width_bus-1:width_bus] : v[width_bus-1:0]);
end

endmodule
