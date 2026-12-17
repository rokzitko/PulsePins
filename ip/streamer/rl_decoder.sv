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
  output reg [WIDTH_DATA-1:0]         out_data,
  output reg [WIDTH_CONTROL-1:0]      out_control,
  output reg                      out_wrreq,

  // Initial previous value for the very first effective run
  input  wire [WIDTH_DATA-1:0]        initial_data
);

  localparam int SHIFT_BITS = $clog2(WIDTH_DATA);

  // ---- op(mode) application: combines previous output with registered data ----
  function automatic logic [WIDTH_DATA-1:0]
  apply_op(input logic [WIDTH_DATA-1:0] prev,
           input logic [WIDTH_DATA-1:0] dat,
           input logic [3:0]        opmode,
           input logic              overshift);
    unique case (bit_op_t'(opmode))
      BITLOAD:  apply_op = dat;           // load
      BITSET, BITOR:   apply_op = prev | dat;
      BITCLEAR: apply_op = prev & ~dat;   // clear bits in mask
      BITFLIP, BITXOR: apply_op = prev ^ dat;
      BITNOT:   apply_op = ~prev;         // invert all bits
      BITAND:   apply_op = prev & dat;    // bitwise AND
      BITXNOR:  apply_op = prev ^~ dat;   // bitwise XNOR (equivalence)
`ifndef DISABLE_VARIABLE_SHIFTS
      BITSLL:   apply_op = overshift ? '0 : prev << dat[SHIFT_BITS-1:0];
      BITSRL:   apply_op = overshift ? '0 : prev >> dat[SHIFT_BITS-1:0];
`endif
      default:   apply_op = dat;           // BITLOAD
    endcase
  endfunction

  // ---- State ----
  logic [WIDTH_DATA-1:0]    curr_data;
  logic [3:0]               curr_opmode;
  logic                     overshift;
  logic [WIDTH_COUNTER-1:0] curr_cnt;        // remaining repeats
  logic [WIDTH_CONTROL-1:0] curr_control;    // pass-through control for this run
  logic run_active, first_sample, last_sample;

  // Only registered flags drive the FIFO handshake. Accept the next record
  // on the final emission, even for consecutive one-sample runs.
  wire can_emit = run_active && !out_almost_full;
  wire can_load_next = !run_active || (last_sample && !out_almost_full);
  wire load_fire = !reset && !reload_initial && can_load_next && in_valid;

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
  wire [WIDTH_DATA-1:0] curr_value = curr_is_prng ? rnd[WIDTH_DATA-1:0] :
      apply_op(prev_value, curr_data, curr_opmode, overshift);

  always_comb
    in_rdreq = load_fire;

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
        curr_data    <= in_data;
        curr_opmode  <= in_opmode;
        overshift    <= |in_data[WIDTH_DATA-1:SHIFT_BITS];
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
