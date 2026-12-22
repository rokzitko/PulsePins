// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

`default_nettype none // turn off implicit data types

// Histogram counter for short binary sequences.
//
// This block observes one selected channel and counts how often each bit pattern of a
// fixed window length appears. It supports two modes:
//   - rolling windows (`rolling=1`): overlapping subsequences
//   - snapshot windows (`rolling=0`): non-overlapping chunks
//
// The resulting histogram is stored as an array of counters indexed by the observed bit
// pattern. A latched copy is exposed to software through `counter_if.sv`.

module seq_counter
#(
  parameter length = 1,          // size of window in bits
  parameter width_addr = length, // address for reading counters: same as length
  parameter width_bus = 32,      // Avalon MM data bus width
  parameter width_ctr = 64,      // Counter sizes
  parameter rolling = 1,         // 1=rolling (overlapping), 0=snapshots (non-overlapping)
  parameter bit ONEHOT_ROWS = 1'b0 // one registered select per histogram row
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

localparam [length-1:0] max_nr = {length{1'b1}}; // last histogram index
localparam width = (length > 1) ? $clog2(length) : 1;
localparam [width-1:0] last = width'(length-1);

logic [width_ctr-1:0] ctr [0:max_nr];   // internal counters
logic [width_ctr-1:0] ctr_r [0:max_nr]; // registered counters for readout
logic [width-1:0] l;  // current data block length counter
logic [length-1:0] w; // current data window; used as histogram index when wr=1
logic wr;             // write flag

// Pipeline input so the window generator and counter update remain simple.
logic d_reg, valid_reg;
always_ff @(posedge d_clk) begin
  if (reset) begin
    d_reg <= 0;
    valid_reg <= 0;
  end else begin
    d_reg <= d;
    valid_reg <= valid;
  end
end

// Decode in the existing write-request stage. Each bin increments locally
// so the counter feedback path does not include a histogram read mux.
logic [max_nr:0] inc_q;

integer i;
always_ff @(posedge d_clk) begin
  for (i = 0; i <= max_nr; i++) begin
    if (reset) begin
      inc_q[i] <= 1'b0;
      ctr[i] <= '0;
    end else begin
      inc_q[i] <= wr && (w == i[length-1:0]);
      if (inc_q[i])
        ctr[i] <= ctr[i]+1'b1;
    end
  end
end

// Both modes shift in the newest bit at the LSB. Once full, rolling
// windows write on every sample; non-overlapping windows start a new fill.
always_ff @(posedge d_clk) begin
  if (reset || !valid_reg) begin
    l <= '0;
    w <= '0;
    wr <= 1'b0;
  end else begin
    w <= length'({w, d_reg});
    wr <= (l == last);
    if (l != last)
      l <= l+1'b1;
    else if (rolling == 0)
      l <= '0;
  end
end

localparam int SNAPSHOT_COUNTERS = 1 << length;
localparam int SNAPSHOT_W = SNAPSHOT_COUNTERS*width_ctr;
logic [SNAPSHOT_W-1:0] snapshot_d;
logic [SNAPSHOT_W-1:0] snapshot_clk;

integer pack_i;
always_comb begin
  for (pack_i = 0; pack_i < SNAPSHOT_COUNTERS; pack_i++) begin
    snapshot_d[pack_i*width_ctr +: width_ctr] = ctr[pack_i];
    ctr_r[pack_i] = snapshot_clk[pack_i*width_ctr +: width_ctr];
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

genvar bank;
generate
  if (ONEHOT_ROWS) begin : gen_banks
    // Exactly one of the four groups can contribute a nonzero word.
    // Retire each local selection on the original result edge.
    localparam int ROWS = SNAPSHOT_COUNTERS/4;
    initial assert (length >= 2 && width_addr == SNAPSHOT_COUNTERS);
    (* preserve *) logic [width_bus-1:0] part [0:3];
    for (bank = 0; bank < 4; bank++) begin : gen_word
      logic [width_ctr-1:0] selected;
      integer row;
      always_comb begin
        selected = '0;
        for (row = bank*ROWS; row < (bank+1)*ROWS; row++)
          selected = selected | ({width_ctr{addr[row]}} & ctr_r[row]);
      end
      always_ff @(posedge clk) begin
        if (clk_reset)
          part[bank] <= '0;
        else
          part[bank] <= high_low ? selected[2*width_bus-1:width_bus] : selected[width_bus-1:0];
      end
    end
    always_comb
      result = part[0] | part[1] | part[2] | part[3];
  end else begin : gen_direct
    wire [width_ctr-1:0] v = ctr_r[addr];
    always_ff @(posedge clk) begin
      if (clk_reset)
        result <= '0;
      else
        result <= high_low ? v[2*width_bus-1:width_bus] : v[width_bus-1:0];
    end
  end
endgenerate

endmodule
