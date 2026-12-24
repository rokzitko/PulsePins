// SPDX-License-Identifier: MIT
// Sequence preprocessor with robust stalling

`default_nettype none
`include "config.vh"

module preprocessor
(
  input  wire                   clk,
  input  wire                   reset,

  // FIFO #1 interface
  input  wire [WIDTH_TOTAL-1:0] din,
  input  wire                   din_valid,
  output wire                   din_ready,

  // FIFO #2 interface
  output wire [WIDTH_TOTAL-1:0] dout,
  output wire                   dout_valid,
  input  wire                   dout_ready
);

  // -------------------------------------------------------------------------
  // Decompose input word
  // -------------------------------------------------------------------------

  logic [WIDTH_CONTROL-1:0] control;
  logic [WIDTH_COUNTER-1:0] counter;
  logic [WIDTH_DATA-1:0]    data;

  assign {control, counter, data} = din;

  wire in_fire = din_valid && din_ready;

  // -------------------------------------------------------------------------
  // Control decoding
  // -------------------------------------------------------------------------

  logic pass_bit, pass, store, replay, discard;

  // 0 = pass, 1 = discard / store / replay
  assign pass_bit = (control[BIT_NOPASS] == 1'b0);

  assign pass    = in_fire &&  pass_bit;
  assign store   = in_fire && (control[BIT_NOPASS] == 1'b1)
                           && (control[BIT_STORE]  == 1'b1)
                           && (control[BIT_REPLAY] == 1'b0);
  assign replay  = in_fire && (control[BIT_NOPASS] == 1'b1)
                           && (control[BIT_STORE]  == 1'b0)
                           && (control[BIT_REPLAY] == 1'b1);
  assign discard = in_fire && (control[BIT_NOPASS] == 1'b1)
                           && (control[BIT_STORE]  == 1'b0)
                           && (control[BIT_REPLAY] == 1'b0); // used in TB

  // -------------------------------------------------------------------------
  // Memory
  // -------------------------------------------------------------------------

  parameter int WIDTH_POSITION = $clog2(MEMORY_POSITIONS);

  (* ramstyle = "M10K, no_rw_check" *) logic [WIDTH_TOTAL-1:0] memory [MEMORY_POSITIONS-1:0];
  logic [WIDTH_POSITION-1:0]   position;
  logic [MEMORY_POSITIONS-1:0] initialized;

  assign position = control[BIT_POSITIONS_LO+WIDTH_POSITION-1:BIT_POSITIONS_LO];

  // Invalidate the slots without resetting the RAM or its output register.
  always_ff @(posedge clk) begin
    if (reset)
      initialized <= '0;
    else if (store)
      initialized[position] <= 1'b1;
  end

  // -------------------------------------------------------------------------
  // Replay configuration and state
  // -------------------------------------------------------------------------

  // length: number of positions to replay (1..MEMORY_POSITIONS); 0 => no replay
  localparam logic [WIDTH_POSITION:0] MAX_REPLAY_LENGTH = (WIDTH_POSITION+1)'(MEMORY_POSITIONS);
  wire [WIDTH_POSITION:0] req_len = data[WIDTH_POSITION:0];
  wire req_len_valid = (req_len != '0) && (data <= MAX_REPLAY_LENGTH);
  wire [MEMORY_POSITIONS-1:0] missing;
  genvar slot;
  generate
    for (slot = 0; slot < MEMORY_POSITIONS; slot = slot+1) begin : gen_missing
      assign missing[slot] = (req_len > slot) && !initialized[slot];
    end
  endgenerate

  logic active;
  logic infinite;
  logic [WIDTH_POSITION-1:0] i, last_index;
  logic [WIDTH_COUNTER-1:0]  j; // remaining repetitions, including the current one
  logic last_cycle;

  wire last_elem = (i == last_index);
  wire [WIDTH_POSITION-1:0] next_i = (active && !last_elem) ? i + 1'b1 : '0;
  logic [WIDTH_TOTAL-1:0] dout_replay_reg;

  // send: we are outputting from replay
  wire send = active;

  // handshakes
  wire pass_fire   = pass  & dout_ready;
  wire replay_fire = send  & dout_ready;

  // Store and replay reads are mutually exclusive. Prefetch slot zero on the
  // command edge and advance the synchronous read only on accepted words.
  // The read data is ignored while idle, so the RAM needs no output reset.
  always_ff @(posedge clk) begin
    if (store && !reset)
      memory[position] <= din;
    if (replay || replay_fire)
      dout_replay_reg <= memory[next_i];
  end

  // Sample the prospective repetition count whenever idle. Only an
  // accepted, legal replay can make it live. The length decoder need
  // not enable the 32-bit counter or its final-cycle comparison.
  always_ff @(posedge clk) begin
    if (reset) begin
      j          <= '0;
      last_cycle <= 1'b0;
    end else if (!active) begin
      j          <= counter;
      last_cycle <= (counter == WIDTH_COUNTER'(1));
    end else if (dout_ready && last_elem && !infinite) begin
      j          <= j - 1'b1;
      last_cycle <= (j == WIDTH_COUNTER'(2));
    end
  end

  // Both finite and infinite replay use the same address sequence. Keep
  // the wide countdown off the RAM address, enable and output paths.
  always_ff @(posedge clk) begin
    if (reset) begin
      active          <= 1'b0;
      infinite        <= 1'b0;
      last_index      <= '0;
      i               <= '0;
    end else if (replay && req_len_valid && !(|missing)) begin
      active     <= 1'b1;
      infinite   <= (counter == '0);
      last_index <= WIDTH_POSITION'(req_len - 1'b1);
      i          <= '0;
    end else if (replay_fire) begin
      i <= next_i;
      if (last_elem && !infinite)
        active     <= !last_cycle;
    end
  end

  // -------------------------------------------------------------------------
  // Outputs and handshakes
  // -------------------------------------------------------------------------

  // Mux between pass-through and replay path
  assign dout = (send ? dout_replay_reg : din);

  // dout_valid pulses exactly on accepted transfers
  assign dout_valid = pass_fire | replay_fire;

  // Ready:
  //  - For pass words, back-pressured by dout_ready.
  //  - For store/replay/discard control words, not back-pressured by dout_ready.
  //  - While replay is active, block new input (matches original behaviour).
  assign din_ready = (pass_bit ? dout_ready : 1'b1) && !active;

endmodule

`default_nettype wire
