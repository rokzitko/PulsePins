// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// Main streamer datapath glue.
//
// This module joins the major internal streamer building blocks:
//   - input buffering in the control clock domain
//   - decode of regular sequence elements
//   - loading/execution of trigger programs
//   - CDC into the output/streaming clock domain
//   - output pacing, gating, and completion/error signaling
//
// Architectural overview lives in `ip/streamer/README.md` and `docs/docs/streamer.md`.

`default_nettype none // turn off implicit data types
`include "config.vh"

module streamer
(
 input wire clk,                            // logic clock
 input wire reset,                          // reset FIFOs and logic

 input wire [WIDTH_TOTAL-1:0] input_data,   // input data = data+counter+control bits
 input wire input_valid,                    // enable for loading data into FIFO
 output wire input_ready,                   // FIFO ready (i.e., not full)

 input wire gate_enable,                    // streamer_clk-domain gate enable
 input wire [WIDTH_DATA-1:0] initial_value, // clk-domain initial value for decoder state
 input wire initial_reload,                 // clk-domain pulse to reload decoder initial state
 input wire [WIDTH_DATA-1:0] initial_value_streamer, // streamer_clk-domain pre-trigger output value

 input wire streamer_clk,                     // clock for data streaming
 output wire [WIDTH_DATA-1:0] qout,         // output stream
 output wire qout_valid,                    // valid/enable for qout
 output wire strobe,                        // strobe signal for output stream (out of phase relative to streamer_clk)
 output wire strobe_enable,                 // (for debugging)
 output wire buffer_error,                  // goes high in case of output buffer underflow
 output wire done,                          // goes high when streaming is complete

 input wire [WIDTH_TRIGGER-1:0] trigger_in, // trigger inputs
 input wire trigger_enable,                 // streamer_clk-domain trigger enable
 input wire trigger_force,                  // streamer_clk-domain manual trigger force
 input wire trigger_reset,                  // streamer_clk-domain trigger reset
 output wire trigger_armed,                 // high if waiting for a trigger event
 output wire trigger_activated,             // high if trigger had been activated and we are streaming out

 input wire stop,                           // streamer_clk-domain stop control
 input wire stop_on_buffer_error,           // streamer_clk-domain buffer-error policy

 // Statistics
 output wire [WIDTH_STAT-1:0] input_fifo1_ctr_in,
 output wire [WIDTH_STAT-1:0] input_fifo1_ctr_out,
 output wire [WIDTH_STAT-1:0] input_fifo2_ctr_in,
 output wire [WIDTH_STAT-1:0] input_fifo2_ctr_out,
 output wire [WIDTH_STAT-1:0] output_fifo_ctr_in,
 output wire [WIDTH_STAT-1:0] output_fifo_ctr_out,

 // Overflow detection
 output wire input_fifo_overflow_in,
 output wire input_fifo_overflow_out,

 output wire stream_active,                 // high after triggering until terminator/reset, even if stopped
 output wire [WIDTH_DATA-1:0] sample_data,  // most recently written FIFO word
 output wire [WIDTH_DATA-1:0] write_data,   // head on the upcoming write
 output wire sample_write,                  // load write_data on this edge
 output wire initial_slot                   // use initial value if no write
);

logic full_i;                // throttling
assign input_ready = ~full_i;

logic [WIDTH_TOTAL-1:0] q_i; // output from input-FIFO
logic rdreq_i;               // request data from input-FIFO
logic empty_i;               // empty input-FIFO

input_fifo fifo_i (
    .clk(clk),
    .reset(reset),

    // input-side ports
    .data(input_data),
    .wrreq(input_valid),
    .full(full_i),

    // output-side ports
    .q(q_i),
    .rdreq(rdreq_i),
    .empty(empty_i),

    .ctr1_in(input_fifo1_ctr_in),
    .ctr1_out(input_fifo1_ctr_out),
    .ctr2_in(input_fifo2_ctr_in),
    .ctr2_out(input_fifo2_ctr_out),
    .overflow_in(input_fifo_overflow_in),
    .overflow_out(input_fifo_overflow_out)
    );

logic [WIDTH_CONTROL-1:0] control;
logic [WIDTH_COUNTER-1:0] counter;
logic [WIDTH_DATA-1:0]    data;
assign {control, counter, data} = q_i; // note the order: control, counter, data

logic is_regular, is_trigger;
assign is_regular = ~control[BIT_TRIGGER];
assign is_trigger = control[BIT_TRIGGER];

logic in_valid_data, in_valid_chain;
assign in_valid_data  = ~empty_i && is_regular; // regular element available in FIFO
assign in_valid_chain = ~empty_i && is_trigger; // trigger element available in FIFO

// Input FIFO consumption is shared between the data path and the trigger-program loader.
// Trigger elements are consumed immediately into the trigger chain, while regular elements
// are pulled only when the RL decoder can accept more work.
logic rdreq_rl_decoder;                  // request for a new element from RL decoder
logic rdreq_chain_trigger;
logic trigger_fifo_full;
wire decoder_ready;
assign rdreq_chain_trigger = in_valid_chain && !trigger_fifo_full; // pop only when the trigger FIFO can accept the element
assign rdreq_i = !empty_i && (is_trigger ? !trigger_fifo_full : decoder_ready);
// synthesis translate_off
always_ff @(posedge clk) if (!reset)
  assert(rdreq_i === (rdreq_rl_decoder | rdreq_chain_trigger))
    else $fatal(1, "Queue consumed a different tuple than the decoder or trigger");
// synthesis translate_on

logic [WIDTH_CONTROL-1:0]  out_control;
logic [WIDTH_DATA-1:0]     out_data;
logic [WIDTH_DATACTRL-1:0] out_q;       // decoder output: (control, data)
logic out_wrreq;                        // write request from decoder
logic out_almost_full;                  // output FIFO nearly full, need to throtle

logic [3:0] in_opmode;
assign in_opmode = control[BIT_MODE_HI:BIT_MODE_LO]; // see config.vh for definitions

rl_decoder rl0 (
    .clk(clk),
    .reset(reset),
    .reload_initial(initial_reload),

    // input to decoder
    .in_data(data),
    .in_control(control),
    .in_counter(counter),
    .in_valid(in_valid_data),
    .in_rdreq(rdreq_rl_decoder),
    .in_ready(decoder_ready),
    .in_opmode(in_opmode),

    .initial_data(initial_value),

     // output from decoder
    .out_data(out_data),
    .out_control(out_control),
    .out_wrreq(out_wrreq),
    .out_almost_full(out_almost_full) // backpressure
);

logic streamer_rst; // reset in streamer_clk domain
sync_bit_3stage sb_inst(
 .clk_dest(streamer_clk),
 .async_in(reset),
 .sync_out(streamer_rst)
);

assign out_q = {out_control, out_data};

logic [WIDTH_DATA-1:0] qout_fifo; // output from FIFO
logic qout_written;
logic retrig_requested;
logic terminal_seen;
logic rdreq;

output_fifo fifo0 (
    .wrclk(clk),
    .reset(reset),

    .data(out_q),
    .wrreq(out_wrreq),
    .almost_full(out_almost_full),

    .qout(qout_fifo),
    .qout_valid(qout_valid),
    .qout_written(qout_written),
    .write_data(write_data),
    .rdreq(rdreq),
    .rdclk(streamer_clk),
    .rdrst(streamer_rst),
    .strobe(strobe),
    .strobe_enable(strobe_enable),
    .done(done),
    .terminal_seen(terminal_seen),
    .buffer_error(buffer_error),
    .retrig_requested(retrig_requested),

    .ctr_in(output_fifo_ctr_in),
    .ctr_out(output_fifo_ctr_out)
    );

// Output advancement happens in the streamer clock domain only after the trigger has
// activated and the effective gate is open.
wire trigger_o;
(* keep *) wire permit_read = !terminal_seen && (!stop_on_buffer_error || !buffer_error) &&
                              !stop && gate_enable;
assign rdreq = trigger_o && permit_read;

(* preserve *) logic trigger_latch;
always_ff @(posedge streamer_clk) begin
  if (streamer_rst) begin
    trigger_latch <= 0;
  end else if (qout_written) begin
    trigger_latch <= 1;
  end
end

assign qout = trigger_latch ? qout_fifo : initial_value_streamer;
assign sample_write = qout_written;
assign initial_slot = streamer_rst || !trigger_latch;
// qout_valid implies qout_written on the preceding edge. That edge
// also sets trigger_latch, so valid-only consumers can skip the idle mux.
assign sample_data = qout_fifo;
// synthesis translate_off
always_ff @(posedge streamer_clk) if (qout_valid)
  assert(trigger_latch && sample_data === qout) else $fatal(1, "Valid sample bypass mismatch");
// synthesis translate_on

logic retrig;
assign retrig = retrig_requested && trigger_o;

logic stream_in_progress;
always_ff @(posedge streamer_clk) begin
  if (streamer_rst || terminal_seen) begin
    stream_in_progress <= 1'b0;
  end else if (trigger_o) begin
    stream_in_progress <= 1'b1;
  end
end

assign stream_active = (stream_in_progress || trigger_o) && !terminal_seen;

chain_trigger ct0 (
    .wrclk(clk),
    .reset(reset),
    .pattern(data[WIDTH_TRIGGER-1:0]),
    .mask(data[2*WIDTH_TRIGGER-1:WIDTH_TRIGGER]),
    .control(control[WIDTH_TRIGGER_CONTROL-1:0]),
    .wrreq(rdreq_chain_trigger),

    .clk(streamer_clk),
    .rst(streamer_rst),
    .i(trigger_in),
    .trigger_enable(trigger_enable),
    .trigger_force(trigger_force),
    .trigger_reset(trigger_reset),
    .retrig(retrig),
    .armed(trigger_armed),
    .wrfull(trigger_fifo_full),
    .o(trigger_o)
    );

// `trigger_activated` is the final runtime enable for output progression. It folds in
// trigger state, explicit stop, terminator consumption, and the optional stop-on-buffer-error policy.
assign trigger_activated = trigger_o && ~terminal_seen && (!stop_on_buffer_error || !buffer_error) && ~stop;

endmodule

`default_nettype wire // turn implicit nets on again to avoid side-effects
