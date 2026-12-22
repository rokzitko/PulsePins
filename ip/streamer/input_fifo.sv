// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// Input FIFO for storing RL encoded data

`default_nettype none // turn off implicit data types
`include "config.vh"

module input_fifo
#(
 parameter int p1 = P_FIFO_IN1,
 parameter int p2 = P_FIFO_IN2
)(
 input wire clk,
 input wire reset,

 // input side
 input wire [WIDTH_TOTAL-1:0] data,
 input wire wrreq,
 output wire full,

 // output side
 output wire [WIDTH_TOTAL-1:0] q,
 input wire rdreq,
 output wire empty,

 output reg [WIDTH_STAT-1:0] ctr1_in,  // FIFO 1, elements clocked in
 output reg [WIDTH_STAT-1:0] ctr1_out, // FIFO 1, elements clocked out
 output reg [WIDTH_STAT-1:0] ctr2_in,  // FIFO 2, elements clocked in
 output reg [WIDTH_STAT-1:0] ctr2_out, // FIFO 2, elements clocked out
 output reg overflow_in,
 output reg overflow_out
);

localparam int almost_shift = 16;

logic rdempty;                 // FIFO 1 empty
logic din_ready;               // preprocessor ready to receive (rdreq to FIFO 1)
logic [WIDTH_TOTAL-1:0] din;         // output from FIFO 1, emitted to preprocessor
logic [WIDTH_TOTAL-1:0] dout;        // output from preprocessor, input to FIFO 2
logic dout_valid;              // valid output from preprocessor

logic [p1-1:0] used1;
logic [p2-1:0] used2;

logic wrreq1;
logic wrreq2;

logic full1;
logic full2;

logic almost_full1;
logic almost_full2;

assign full = almost_full1;
assign wrreq1 = wrreq && ~almost_full1;
assign wrreq2 = dout_valid && ~almost_full2;

// Statistics counters
`define HAS_INPUT_FIFO_COUNTERS
`ifdef HAS_INPUT_FIFO_COUNTERS
  // Keep the ready/valid path off the wide counter enables. The accepted
  // bit belongs to the current count, including on a simultaneous CSR read.
  (* preserve *) logic [3:0] accepted;
  logic [WIDTH_STAT-1:0] base1_in, base1_out, base2_in, base2_out;
  assign ctr1_in  = base1_in  + WIDTH_STAT'(accepted[0]);
  assign ctr1_out = base1_out + WIDTH_STAT'(accepted[1]);
  assign ctr2_in  = base2_in  + WIDTH_STAT'(accepted[2]);
  assign ctr2_out = base2_out + WIDTH_STAT'(accepted[3]);
  always_ff @(posedge clk) begin
    if (reset) begin
      accepted <= '0;
      {base1_in, base1_out, base2_in, base2_out} <= '0;
    end else begin
      accepted <= {rdreq && !empty, wrreq2, din_ready && !rdempty, wrreq1};
      {base1_in, base1_out, base2_in, base2_out} <= {ctr1_in, ctr1_out, ctr2_in, ctr2_out};
    end
  end
`endif

stream_input_queue #(.AW(p1), .MARGIN(almost_shift))
inst1
(
 .clock   (clk),
 .sclr    (reset),

 .data    (data),
 .wrreq   (wrreq1),
 .full    (full1),
 .almost_full (almost_full1),

 .q       (din),
 .rdreq   (din_ready),
 .empty   (rdempty),

 .usedw   (used1)
);

// Filter stage
preprocessor proc (
  .clk(clk),
  .reset(reset),

  .din(din),
  .din_valid(~rdempty),            // valid when fifo_in not empty
  .din_ready(din_ready),

  .dout(dout),
  .dout_valid(dout_valid),
  .dout_ready(~almost_full2)       // ready if fifo_out can accept
);

stream_input_queue #(.AW(p2), .MARGIN(almost_shift))
inst2
(
 .clock   (clk),
 .sclr    (reset),

 .data    (dout),
 .wrreq   (wrreq2),
 .full    (full2),
 .almost_full (almost_full2),

 .q       (q),
 .rdreq   (rdreq),
 .empty   (empty),

 .usedw   (used2)
);

// Detect true FIFO overflows (latch). almost_full is normal backpressure, not an error.
always_ff @(posedge clk) begin
  if (reset) begin
    overflow_in <= 0;
  end else begin
    if (wrreq1 && full1) begin
      overflow_in <= 1;
    end
  end
end

always_ff @(posedge clk) begin
  if (reset) begin
    overflow_out <= 0;
  end else begin
    if (wrreq2 && full2) begin
      overflow_out <= 1;
    end
  end
end

endmodule

// Two-cycle write-to-visible latency, one transfer per clock when primed.
// The registered head is part of the advertised capacity. The RAM holds
// the tail, with its first word prefetched even when the head is stalled.
module stream_input_queue #(
  parameter int AW = P_FIFO_IN1,
  parameter int MARGIN = 16
)(
  input wire clock, sclr, wrreq, rdreq,
  input wire [WIDTH_TOTAL-1:0] data,
  output wire [WIDTH_TOTAL-1:0] q,
  output wire empty, full, almost_full,
  output wire [AW-1:0] usedw
);
  localparam int DEPTH = 1 << AW;
  (* ramstyle = "M10K, no_rw_check" *) logic [WIDTH_TOTAL-1:0] even_mem [0:DEPTH/2-1];
  (* ramstyle = "M10K, no_rw_check" *) logic [WIDTH_TOTAL-1:0] odd_mem [0:DEPTH/2-1];
  logic [AW-1:0] wr;
  // Post each write immediately, then subtract the accepted read on
  // the following edge. The pop bit already counts towards all flags.
  logic [AW:0] posted;
  (* preserve *) logic popped;
  wire [AW:0] used = posted - (AW+1)'(popped);
  (* preserve *) logic [AW-2:0] even_addr, odd_addr;
  (* preserve *) logic phase;
  (* preserve *) logic tail_valid;
  (* preserve *) logic near_limit;
  (* preserve *) logic [WIDTH_TOTAL-1:0] head;
  (* preserve *) logic head_valid;
  logic [WIDTH_TOTAL-1:0] even_q, odd_q, incoming;
  wire [WIDTH_TOTAL-1:0] ram_q = phase ? odd_q : even_q;
  logic forward;
  assign q = head;
  assign empty = !head_valid;
  assign full = posted[AW] && !popped;
  assign almost_full = near_limit;
  assign usedw = used[AW-1:0];

  wire push = wrreq && !full;
  wire pop = rdreq && head_valid;
  // More than one word behind the head: posted > 1 + head_valid + popped.
  wire second_tail = |posted[AW:2] ||
                     (posted[1] && (posted[0] ? !(head_valid && popped) :
                                                !(head_valid || popped)));
  wire refresh = empty || rdreq;
  wire take = refresh && tail_valid;
  (* keep *) wire [AW:0] added = posted + 1'b1;
  (* keep *) wire [AW:0] removed = posted - 1'b1;
  wire below = posted == (AW+1)'(DEPTH-MARGIN-1);
  wire equal = posted == (AW+1)'(DEPTH-MARGIN);
  wire above = posted == (AW+1)'(DEPTH-MARGIN+1);

  // Fetch the first two tail slots in parallel. Neither M10K address
  // depends on this cycle's trigger/decoder read decision. A simultaneous
  // write to the selected slot is always forwarded, never read from RAM.
  always_ff @(posedge clock) begin
    // When not full the slot at wr is unowned. Write it every cycle,
    // including while idle; only a push commits it or forwards its data.
    // No ready/valid path reaches an M10K write-enable input.
    if (!full) begin
      if (wr[0])
        odd_mem[wr[AW-1:1]] <= data;
      else
        even_mem[wr[AW-1:1]] <= data;
    end
    even_q <= even_mem[even_addr];
    odd_q <= odd_mem[odd_addr];
    incoming <= data;
    // A write hits the next fetch exactly when no older tail remains.
    // Avoid the request -> address carry chain -> comparison path.
    forward <= push && (!tail_valid || (take && !second_tail));
    // Only a stalled valid head must hold. An unowned slot can sample
    // the prefetch regardless of tail occupancy, even on a collision.
    // head_valid and the read pointers still require a real tail word.
    if (refresh)
      head <= forward ? incoming : ram_q;
  end

  always_ff @(posedge clock) begin
    if (sclr) begin
      wr <= '0;
      phase <= 1'b0;
      even_addr <= '0;
      odd_addr <= '0;
      tail_valid <= 1'b0;
      posted <= '0;
      popped <= 1'b0;
      near_limit <= 1'b0;
      head_valid <= 1'b0;
    end else begin
      if (push)
        wr <= wr + 1'b1;
      if (take) begin
        if (phase)
          odd_addr <= odd_addr + 1'b1;
        else
          even_addr <= even_addr + 1'b1;
        phase <= !phase;
      end
      tail_valid <= push || (take ? second_tail : tail_valid);
      popped <= pop;
      if (push != popped)
        posted <= popped ? removed : added;
      // Update the registered flag only when crossing the boundary. It
      // represents the same occupancy as used, even on a concurrent pop.
      if (push && !pop && (popped ? equal : below))
        near_limit <= 1'b1;
      else if (pop && !push && (popped ? above : equal))
        near_limit <= 1'b0;
      if (refresh)
        head_valid <= tail_valid;
    end
  end
endmodule

`default_nettype wire // turn implicit nets on again to avoid side-effects
