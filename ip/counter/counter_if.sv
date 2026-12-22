// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

`default_nettype none

// Software-visible wrapper for the integrated counter/measurement subsystem.
//
// Responsibilities of this module:
//   - expose one compact Avalon-MM programming surface for several instruments
//   - select observed input channels through small mux helpers
//   - synchronize latch/reset control into the sampled-data clock domain
//   - multiplex the chosen instrument result back to software
//
// Architectural overview lives in `ip/counter/README.md` and `docs/docs/counter.md`.

module counter_if
#(
 parameter width_data = 32,      // number of inputs
 parameter width_bus  = 32,      // Avalon bus width
 parameter width_addr = 8        // maximal address width for "instruments"
)(
 input wire clk,   // system clock
 input wire reset, // global reset

 input wire [width_data-1:0] d,
 input wire d_valid,
 input wire d_clk,

 // Avalon-MM port for control
 input wire [3:0] avs_s0_address,
 input wire avs_s0_read,
 input wire avs_s0_write,
 output reg [31:0] avs_s0_readdata,
 input wire [31:0] avs_s0_writedata
);

logic reset_all, d_reset; // reset signal synchronized into the data clock domain
logic d_cdc_reset;        // global-only reset for CDC handshakes in the data clock domain
cdc_twoff sync_cdc_reset (.clk_dst(d_clk), .d_async(reset), .q_sync(d_cdc_reset));
cdc_twoff sync_reset (.clk_dst(d_clk), .d_async(reset | reset_all), .q_sync(d_reset));

logic latch_all, d_latch; // latch signal + sync'd version
cdc_twoff sync_latch (.clk_dst(d_clk), .d_async(latch_all), .q_sync(d_latch));

localparam int width_ch = $clog2(width_data); // 32 -> 5
localparam int width_instr = 4;

// These control selections live in the Avalon/control domain and steer readout and
// channel routing rather than representing sampled signal data themselves.
logic [width_instr-1:0] instr;
logic high_low;
logic [width_addr-1:0] addr;

// Register data
logic [width_data-1:0] d_reg;
logic d_valid_reg;

// The full input bus is registered here for simplicity. Only a few selected channels are used
// downstream, so this remains a candidate for later area-focused optimization rather than a
// functional requirement.
always_ff @(posedge d_clk) begin
  if (d_reset) begin
    d_reg <= '0;
    d_valid_reg <= 0;
  end else begin
    d_reg <= d;
    d_valid_reg <= d_valid;
  end
end

// Channel selectors feeding the various instruments. Most blocks observe `sel0`, while
// correlation and timing measurements additionally use `sel1` and `sel2`.
localparam width_sel = $clog2(width_data); // 32 -> 5
logic [width_sel-1:0] sel0;
logic [width_sel-1:0] sel1, sel2;
logic [width_sel-1:0] sel_write_data;
logic [width_sel-1:0] d_sel1, d_sel2;
localparam int ROUTE_W = width_data + 2*width_sel;
logic [ROUTE_W-1:0] route_src, route_next;
(* preserve *) logic [ROUTE_W-1:0] route_dst;
logic [width_data-1:0] d_mask;

assign sel_write_data = avs_s0_writedata[width_sel-1:0];

logic sel_cdc_update;
assign sel_cdc_update = avs_s0_write &&
                        (avs_s0_address == 4'd4 ||
                         avs_s0_address == 4'd5 ||
                         avs_s0_address == 4'd6);

// Decode both alternatives before the mux. The ordinary mailbox uses
// src_data only when src_update is true, so the write strobe need not
// reach the incoming data path. Keep simultaneous selector updates atomic.
(* keep *) wire [width_data-1:0] held_mask = width_data'(1) << sel0;
(* keep *) wire [width_data-1:0] write_mask = width_data'(1) << sel_write_data;
assign route_src = {avs_s0_address == 4'd6 ? sel_write_data : sel2,
                    avs_s0_address == 4'd5 ? sel_write_data : sel1,
                    avs_s0_address == 4'd4 ? write_mask : held_mask};
cdc_bus_update #(
  .WIDTH(ROUTE_W),
  .PRECOMMIT(1'b1),
  .RESET_VALUE(ROUTE_W'(1))
) selector_cdc (
  .src_clk(clk),
  .src_reset(reset),
  .src_data(route_src),
  .src_update(sel_cdc_update),
  .src_busy(),
  .dst_clk(d_clk),
  .dst_reset(d_cdc_reset),
  .dst_accept(1'b1),
  .dst_data(route_next),
  .dst_valid(),
  .dst_pending()
);

// Apply the committing primary mask to the same input word that fills
// d_reg. Keep only the final OR after this edge. A local count reset can
// suppress data independently of a global selector-mailbox reset.
localparam int GROUPS = (width_data+3)/4;
wire [ROUTE_W-1:0] route_commit = d_cdc_reset ? ROUTE_W'(1) : route_next;
wire [4*GROUPS-1:0] selected = (4*GROUPS)'(d & route_commit[width_data-1:0]);
(* preserve *) logic [GROUPS-1:0] d_groups;
always_ff @(posedge d_clk) begin
  route_dst <= route_commit;
  for (int g = 0; g < GROUPS; g++)
    d_groups[g] <= !d_reset && |selected[4*g +: 4];
end
assign { d_sel2, d_sel1, d_mask } = route_dst;
wire d0 = |d_groups;

logic d1, d2;
mux32to2 #(.WIDTH(width_data)) mux2 (
  .in(d_reg),
  .sel1(d_sel1),
  .sel2(d_sel2),
  .out1(d1),
  .out2(d2)
);

logic [width_bus-1:0] result_bc;
logic overflow_bc;

// Keep the readout selects near the two wide local word muxes. All
// copies sample the same Avalon write as the shared register.
(* preserve, dont_merge *) logic basic_half, packet_half;
(* preserve, dont_merge *) logic [2:0] basic_addr, packet_addr;
always_ff @(posedge clk) begin
  if (reset) begin
    basic_half <= 0;
    packet_half <= 0;
    basic_addr <= '0;
    packet_addr <= '0;
  end else if (avs_s0_write) begin
    if (avs_s0_address == 4'd2) begin
      basic_half <= avs_s0_writedata[0];
      packet_half <= avs_s0_writedata[0];
    end
    if (avs_s0_address == 4'd3) begin
      basic_addr <= avs_s0_writedata[2:0];
      packet_addr <= avs_s0_writedata[2:0];
    end
  end
end

basic_counter bc (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(d_clk),
  .d_cdc_reset(d_cdc_reset),
  .d_reset(d_reset),
  .d(d0),
  .d_valid(d_valid_reg),
  .d_latch(d_latch),
  .high_low(basic_half),
  .addr(basic_addr),
  .result(result_bc),
  .overflow(overflow_bc)
);

logic [width_bus-1:0] result_rc;

// Keep the run-statistics read mux local, on the same CSR write edge.
(* preserve, dont_merge, maxfan = 48 *) logic [3:0] runs_addr;
(* preserve, dont_merge, maxfan = 48 *) logic runs_half;
always_ff @(posedge clk) begin
  if (reset) begin
    runs_addr <= '0;
    runs_half <= 0;
  end else if (avs_s0_write) begin
    if (avs_s0_address == 4'd2)
      runs_half <= avs_s0_writedata[0];
    if (avs_s0_address == 4'd3)
      runs_addr <= avs_s0_writedata[3:0];
  end
end

runs_counter rc (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(d_clk),
  .d_cdc_reset(d_cdc_reset),
  .reset(d_reset),
  .d(d0),
  .valid(d_valid_reg),
  .latch(d_latch),
  .high_low(runs_half),
  .addr(runs_addr),
  .result(result_rc)
);

logic [width_bus-1:0] result_ps;
logic overflow_ps;

packet_stats ps (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(d_clk),
  .d_cdc_reset(d_cdc_reset),
  .reset(d_reset),
  .valid(d_valid_reg),
  .latch(d_latch),
  .high_low(packet_half),
  .addr(packet_addr),
  .result(result_ps),
  .overflow(overflow_ps)
);

// Timing capture samples selected data-domain levels in `clk`, so synchronize the
// levels before deriving start/stop pulses.
(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED" *)
logic [1:0] d_timing_sync1, d_timing_sync;

always_ff @(posedge clk) begin
  if (reset) begin
    d_timing_sync1 <= '0;
    d_timing_sync <= '0;
  end else begin
    d_timing_sync1 <= { d2, d1 };
    d_timing_sync <= d_timing_sync1;
  end
end

logic d1_prev, d2_prev;

always_ff @(posedge clk) begin
  if (reset) begin
    d1_prev <= 0;
    d2_prev <= 0;
  end else begin
    d1_prev <= d_timing_sync[0];
    d2_prev <= d_timing_sync[1];
  end
end

logic start_async1, start_async2;
logic stop_async1, stop_async2;

always @(posedge clk) begin
  if (reset) begin
    start_async1 <= 0;
    stop_async1 <= 0;
    start_async2 <= 0;
    stop_async2 <= 0;
  end else begin
    start_async1 <= d_timing_sync[0] && !d1_prev;
    stop_async1 <= !d_timing_sync[0] && d1_prev;
    start_async2 <= d_timing_sync[1] && !d2_prev;
    stop_async2 <= !d_timing_sync[1] && d2_prev;
  end
end

logic ready_tc1;
logic ready_tc2;
logic [width_bus-1:0] result_tc1;
logic [width_bus-1:0] result_tc2;

time_counter tc1 (
  .clk(clk), // system clock here!
  .reset(reset | reset_all),
  .start_async(start_async1),
  .stop_async(stop_async1),
  .high_low(high_low),
  .result(result_tc1),
  .ready(ready_tc1)
);

time_counter tc2 (
  .clk(clk), // system clock here!
  .reset(reset | reset_all),
  .start_async(start_async2),
  .stop_async(stop_async2),
  .high_low(high_low),
  .result(result_tc2),
  .ready(ready_tc2)
);

logic [width_bus-1:0] result_ac;

// Integrated autocorrelation/crosscorrelation lag depth. Address 0 reports the total,
// addresses 1..c_len report lag accumulators. Keep this synchronized with
// `integrated_correlation_lag_depth` in c++/counter.hh and the notes in
// docs/docs/counter.md and ip/counter/README.md.
localparam c_len = 3;
localparam c_width = $clog2(c_len+1); // 4 -> 2

autocorrelation #(
  .length(c_len),
  .width_addr(c_width)
) acdeep (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(d_clk),
  .d_cdc_reset(d_cdc_reset),
  .reset(d_reset),
  .d(d0), // d0 here!
  .valid(d_valid_reg),
  .latch(d_latch),
  .high_low(high_low),
  .addr(addr[c_width-1:0]),
  .result(result_ac)
);

logic [width_bus-1:0] result_sc;

// Decode only the payload. Late Avalon write strobes select a register
// enable instead of feeding a second address mux before the decoder.
(* preserve *) logic [15:0] histogram_row;
(* preserve, dont_merge, maxfan = 48 *) logic histogram_half;
always_ff @(posedge clk) begin
  if (reset) begin
    histogram_row <= 16'b1;
    histogram_half <= 0;
  end else if (avs_s0_write) begin
    if (avs_s0_address == 4'd3)
      histogram_row <= 16'b1 << avs_s0_writedata[3:0];
    if (avs_s0_address == 4'd2)
      histogram_half <= avs_s0_writedata[0];
  end
end

seq_counter #(
  .length(4),
  .width_addr(16),
  .ONEHOT_ROWS(1'b1),
  .rolling(0)
) sc (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(d_clk),
  .d_cdc_reset(d_cdc_reset),
  .reset(d_reset),
  .d(d0),
  .valid(d_valid_reg),
  .latch(d_latch),
  .high_low(histogram_half),
  .addr(histogram_row),
  .result(result_sc)
);

`ifdef COUNTER_CC
logic [width_bus-1:0] result_cc;

crosscorrelation #(
  .length(c_len),
  .width_addr(c_width)
) ccdeep (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(d_clk),
  .d_cdc_reset(d_cdc_reset),
  .reset(d_reset),
  .d1(d1), // d1, d2 here!
  .d2(d2),
  .valid(d_valid_reg),
  .latch(d_latch),
  .high_low(high_low),
  .addr(addr[c_width-1:0]),
  .result(result_cc)
);
`endif

always_ff @(posedge clk) begin
  if (reset) begin
    instr <= 0;
    high_low <= 0;
    addr <= 0;
    sel0 <= 0;
    sel1 <= 0;
    sel2 <= 0;
    latch_all <= 0;
    reset_all <= 0;
  end else if (avs_s0_write) begin
    // The Avalon register model is intentionally small: software selects instrument,
    // result word, and observed channels, then pulses latch/reset as needed.
    case (avs_s0_address)
      3'b001: instr      <= avs_s0_writedata[width_instr-1:0];
      3'b010: high_low   <= avs_s0_writedata[0];
      3'b011: addr       <= avs_s0_writedata[width_addr-1:0];
      3'b100: sel0       <= avs_s0_writedata[width_sel-1:0];
      3'b101: sel1       <= avs_s0_writedata[width_sel-1:0];
      3'b110: sel2       <= avs_s0_writedata[width_sel-1:0];
      3'b111: { latch_all, reset_all } <= avs_s0_writedata[1:0];
    endcase
  end
end

logic [width_bus-1:0] result;

always_comb begin
  // Instruments run in parallel; software sees a muxed readout selected by `instr`.
  unique case (instr)
    4'b0001: result = result_bc;
    4'b0010: result = result_rc;
    4'b0011: result = result_sc;
    4'b0100: result = '0;
    4'b0101: result = result_ps;
    4'b0110: result = result_ac;
`ifdef COUNTER_CC
    4'b0111: result = result_cc;
`endif
    4'b1000: result = result_tc1;
    4'b1001: result = result_tc2;
    default: result = '0;
  endcase
end

always_ff @(posedge clk) begin
  if (reset) begin
    avs_s0_readdata <= 0;
  end else if (avs_s0_read) begin
    // Besides the selected result word, software can directly observe overflow and
    // time-counter ready status through a few fixed readback locations.
    case (avs_s0_address)
      4'b0000: avs_s0_readdata <= result;
      4'b0001: avs_s0_readdata <= overflow_bc;
      4'b0010: avs_s0_readdata <= overflow_ps;
      4'b0011: avs_s0_readdata <= { ready_tc2, ready_tc1 };
      default: avs_s0_readdata <= 0;
    endcase
  end
end

endmodule: counter_if

`default_nettype wire
