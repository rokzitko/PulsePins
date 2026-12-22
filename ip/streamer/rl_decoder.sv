// SPDX-License-Identifier: MIT
// Copyright (c) 2025-2026 Rok Zitko

// Runlength decoder core

//`default_nettype none // turn off implicit data types
`include "config.vh"

// Show-ahead input FIFO (in_valid/rdreq) -> masked RLE decode -> throttled output FIFO
module rl_decoder
(
  input  wire                     clk,
  input  wire                     reset,          // active-high reset
  input  wire                     reload_initial, // reload previous-value state from initial_data

  // Input FIFO (show-ahead semantics)
  input  wire                     in_valid,       // tuple valid (not empty)
  input  wire [WIDTH_DATA-1:0]    in_data,
  input  wire [WIDTH_CONTROL-1:0] in_control,     // carried through, unmodified
  input  wire [WIDTH_COUNTER-1:0] in_counter,     // repeat count
  input  wire [3:0]               in_opmode,      // 00 load, 01 clear, 10 set, 11 flip, etc.
  output reg                      in_rdreq,       // pop current tuple on next clk

  // Output FIFO (throttled)
  input  wire                     out_almost_full,
  (* preserve *) output reg [WIDTH_DATA-1:0] out_data,
  output reg [WIDTH_CONTROL-1:0]      out_control,
  output reg                      out_wrreq,

  // Initial previous value for the very first effective run
  input  wire [WIDTH_DATA-1:0]        initial_data,
  output wire                     in_ready        // accepts a regular tuple on this edge
);

  localparam int SHIFT_BITS = $clog2(WIDTH_DATA);

  // Decode bias and pass mask in parallel. Each output bit is the bias
  // XOR the masked, rotated previous bit. Discard logical shift wraparound.
  localparam logic [WIDTH_DATA-1:0] ONES = {WIDTH_DATA{1'b1}};
  logic [WIDTH_DATA-1:0] if_zero, pass;
  logic [SHIFT_BITS-1:0] rotate;
  wire [SHIFT_BITS-1:0] amount = in_data[SHIFT_BITS-1:0];
  wire overshift = |in_data[WIDTH_DATA-1:SHIFT_BITS];
  always_comb begin
    rotate = '0;
    unique case (bit_op_t'(in_opmode))
      BITSET, BITOR:   {if_zero, pass} = {in_data, ~in_data};
      BITCLEAR:        {if_zero, pass} = {~ONES, ~in_data};
      BITFLIP, BITXOR: {if_zero, pass} = {in_data, ONES};
      BITNOT:          {if_zero, pass} = {ONES, ONES};
      BITAND:          {if_zero, pass} = {~ONES, in_data};
      BITXNOR:         {if_zero, pass} = {~in_data, ONES};
`ifndef DISABLE_VARIABLE_SHIFTS
      BITSLL: begin
        rotate = -amount;
        if_zero = '0;
        pass = overshift ? '0 : ONES << amount;
      end
      BITSRL: begin
        rotate = amount;
        if_zero = '0;
        pass = overshift ? '0 : ONES >> amount;
      end
`endif
      default: {if_zero, pass} = {in_data, ~ONES};
    endcase
  end

  // ---- State ----
  (* preserve *) logic [WIDTH_DATA-1:0] map_zero, pass_mask;
  (* preserve *) logic [SHIFT_BITS-1:0] rotation;
  logic [WIDTH_COUNTER-1:0] curr_cnt;        // remaining repeats
  logic [WIDTH_CONTROL-1:0] curr_control;    // pass-through control for this run
  logic run_active, first_sample, last_sample;

  // Only registered flags drive the FIFO handshake. Accept the next record
  // on the final emission, even for consecutive one-sample runs.
  wire can_emit = run_active && !out_almost_full;
  wire can_load_next = !run_active || (last_sample && !out_almost_full);
  wire load_fire = !reset && !reload_initial && can_load_next && in_valid;
  // Give the shared queue an independent, single-LUT readiness test.
  // Neither tuple validity nor the trigger flag feeds this calculation.
  (* keep *) wire queue_ready = !reset && !reload_initial &&
                                (!run_active || (last_sample && !out_almost_full));
  assign in_ready = queue_ready;

`ifndef DISABLE_PRNG
  logic [63:0] rnd;
  wire curr_is_prng = curr_control[BIT_PRNG];
  prng_xoroshiro128plus prng(
    .clk(clk),
    .rst_n(~reset),
    .en(can_emit && curr_is_prng && !reload_initial),
    .reseed(1'b0),
    .rnd(rnd),
    .seed(128'd123456789) // fixed seed
  );
`else
  wire curr_is_prng = 1'b0;
  wire [63:0] rnd = '0;
`endif

  // Apply the operation on the first emission rather than on load. The output
  // register already holds the correct base, including the last PRNG sample.
  wire [WIDTH_DATA-1:0] prev_value = out_data;
  // Rotate modulo a power of two in 4:1 steps. The logical-width pass
  // mask above suppresses wrapped bits, including shifts by 24 or 48.
  localparam int PAD = 1 << SHIFT_BITS;
  localparam int LEVELS = (SHIFT_BITS+1)/2;
  wire [2*LEVELS-1:0] distance = (2*LEVELS)'(rotation);
  wire [PAD-1:0] stage [0:LEVELS];
  assign stage[0] = PAD'(prev_value);
  genvar level;
  generate
    for (level = 0; level < LEVELS; level = level+1) begin : gen_rotate
      wire [2*PAD-1:0] doubled = {stage[level], stage[level]};
      (* keep *) wire [PAD-1:0] rotated = doubled[(distance[2*level +: 2] * (1 << (2*level))) +: PAD];
      assign stage[level+1] = rotated;
    end
  endgenerate
  wire [WIDTH_DATA-1:0] routed = stage[LEVELS][WIDTH_DATA-1:0];
  wire [WIDTH_DATA-1:0] bias = curr_is_prng ? rnd[WIDTH_DATA-1:0] : map_zero;
  wire [WIDTH_DATA-1:0] curr_value = bias ^ (routed & pass_mask);

  always_comb
    in_rdreq = load_fire;

  // Only a live run needs its map held. Capture on every available slot
  // so reload, reset and input validity do not fan out to all map bits.
  // A speculative map is overwritten by the next accepted record.
  always_ff @(posedge clk) begin
    if (can_load_next) begin
      map_zero <= if_zero;
`ifndef DISABLE_PRNG
      pass_mask <= in_control[BIT_PRNG] ? '0 : pass;
`else
      pass_mask <= pass;
`endif
      rotation <= rotate;
    end
  end

  // ---- Main process ----
  always_ff @(posedge clk) begin
    if (reset || reload_initial) begin
      run_active  <= 1'b0;
      first_sample<= 1'b0;
      last_sample <= 1'b0;
      curr_cnt    <= '0;
      curr_control<= '0;
      out_wrreq   <= 1'b0;
      out_data    <= initial_data;
      out_control <= '0;
    end else begin
      out_wrreq <= can_emit;
      if (can_emit) begin
        out_control <= curr_control;
        if (first_sample || curr_is_prng)
          out_data <= curr_value;
      end

      if (load_fire) begin
        // A zero count consumes the record without changing the last output.
        run_active   <= (in_counter != '0);
        first_sample <= 1'b1;
        last_sample  <= (in_counter == WIDTH_COUNTER'(1));
        curr_cnt     <= in_counter;
        curr_control <= in_control;
      end else if (can_emit) begin
        run_active   <= !last_sample;
        first_sample <= 1'b0;
        last_sample  <= (curr_cnt == WIDTH_COUNTER'(2));
        curr_cnt     <= curr_cnt - 1'b1;
      end
    end
  end

  // ---- Simulation guards ----
  // synthesis translate_off
  always_ff @(posedge clk) if (!reset) begin
    assert(!(in_rdreq && !in_valid))
      else $fatal(1, "in_rdreq asserted when input not valid");
  end
  // synthesis translate_on

endmodule
