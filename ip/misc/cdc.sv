// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Rok Zitko

// Reusable clock-domain crossing helpers.
//
// These helpers cover the common PulsePins CDC cases:
// - individual level bits,
// - latest-value multi-bit configuration updates,
// - continuously refreshed multi-bit readback snapshots.

`default_nettype none

module cdc_bit_sync #(
  parameter int STAGES = 3,
  parameter bit RESET_VALUE = 1'b0
)(
  input  wire dst_clk,
  input  wire dst_reset,
  input  wire async_in,
  output wire sync_out
);

  initial assert (STAGES >= 2)
    else $error("cdc_bit_sync requires at least two stages");

  (*
  altera_attribute = {
    "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"; ",
    "-name DONT_MERGE_REGISTER ON; ",
    "-name PRESERVE_REGISTER ON" }
  *) logic [STAGES-1:0] sync_ff;

  always_ff @(posedge dst_clk) begin
    if (dst_reset)
      sync_ff <= {STAGES{RESET_VALUE}};
    else
      sync_ff <= {sync_ff[STAGES-2:0], async_in};
  end

  assign sync_out = sync_ff[STAGES-1];

endmodule

module cdc_bus_update #(
  parameter int WIDTH = 1,
  parameter logic [WIDTH-1:0] RESET_VALUE = '0,
  parameter bit SAMPLE_AHEAD = 1'b0,
  parameter bit BANKED = 1'b0,
  parameter bit PRECOMMIT = 1'b0,
  parameter bit NEXT_VALUE = 1'b0,
  parameter bit OFFER = 1'b0,
  parameter logic [WIDTH-1:0] PRECOMMIT_MASK = {WIDTH{1'b1}}
)(
  input  wire             src_clk,
  input  wire             src_reset,
  input  wire [WIDTH-1:0] src_data,
  input  wire             src_update,
  output wire             src_busy,

  input  wire             dst_clk,
  input  wire             dst_reset,
  input  wire             dst_accept,
  output logic [WIDTH-1:0] dst_data,
  output logic             dst_valid,
  output wire              dst_pending
);

  // src_reset and dst_reset must represent the same logical reset event for this toggle
  // handshake. If only the payload-producing logic resets, keep this helper out of reset so
  // request/ack phase is preserved.

  // Source holds src_send_data stable from request toggle until the destination has sampled it
  // and returned the acknowledgement toggle. Additional source updates collapse to latest value.
  // dst_valid is a one-dst_clk-cycle pulse each time data is committed.
  logic [WIDTH-1:0] src_send_data;
  logic [WIDTH-1:0] src_pending_data;
  logic             src_pending_valid;
  logic             src_req_tgl;
  logic             src_inflight;

  logic src_ack_sync_d;
  logic dst_ack_tgl;

  (*
  altera_attribute = {
    "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"; ",
    "-name DONT_MERGE_REGISTER ON; ",
    "-name PRESERVE_REGISTER ON" }
  *) logic src_ack_meta, src_ack_sync;

  wire src_ack_event = src_ack_sync ^ src_ack_sync_d;
  wire src_can_send = !src_inflight || src_ack_event;

  // Keep the write enables local to each 64-bit slice. Only src_req_tgl
  // crosses domains. These copies follow it on exactly the same edges.
  localparam int SLICES = (WIDTH + 63) / 64;
  (* preserve, dont_merge *) logic [SLICES-1:0] bank_phase;

  // Wide snapshots can use the two existing registers as alternate banks.
  // Phase 0 owns src_send_data, phase 1 owns src_pending_data. A fresh
  // sample writes only the opposite bank, even on an ack/send coincidence.
  // Its contents stay fixed from the request until the returned ack.
  initial assert (!(SAMPLE_AHEAD && BANKED) && !(PRECOMMIT && (BANKED || SAMPLE_AHEAD)) &&
                  !(NEXT_VALUE && (PRECOMMIT || BANKED || SAMPLE_AHEAD)))
    else $error("BANKED, PRECOMMIT, NEXT_VALUE and SAMPLE_AHEAD are mutually exclusive");
  initial assert (!OFFER || NEXT_VALUE)
    else $error("OFFER requires NEXT_VALUE");

  always_ff @(posedge src_clk) begin
    if (src_reset) begin
      // Neither bank is observable before an update writes it and sends
      // a request. Reset the handshake and destination, not the wide banks.
      if (!BANKED) begin
        src_send_data     <= RESET_VALUE;
        src_pending_data  <= RESET_VALUE;
      end else begin
        bank_phase        <= '0;
      end
      src_pending_valid   <= 1'b0;
      src_req_tgl         <= 1'b0;
      src_inflight        <= 1'b0;
      src_ack_meta        <= 1'b0;
      src_ack_sync        <= 1'b0;
      src_ack_sync_d      <= 1'b0;
    end else begin
      src_ack_meta       <= dst_ack_tgl;
      src_ack_sync       <= src_ack_meta;
      src_ack_sync_d     <= src_ack_sync;

      if (src_ack_event)
        src_inflight <= 1'b0;

      if (src_update) begin
        if (BANKED) begin
          for (int i = 0; i < WIDTH; i++) begin
            if (bank_phase[i/64])
              src_send_data[i] <= src_data[i];
            else
              src_pending_data[i] <= src_data[i];
          end
        end else begin
          src_pending_data <= src_data;
        end
        src_pending_valid <= 1'b1;
      end

      if (src_can_send && (src_update || src_pending_valid)) begin
        if (!BANKED)
          src_send_data <= src_update ? src_data : src_pending_data;
        else
          bank_phase <= {SLICES{~src_req_tgl}};
        src_req_tgl       <= ~src_req_tgl;
        src_inflight      <= 1'b1;
        src_pending_valid <= 1'b0;
      end
    end
  end

  assign src_busy = src_inflight || src_pending_valid;

  (*
  altera_attribute = {
    "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"; ",
    "-name DONT_MERGE_REGISTER ON; ",
    "-name PRESERVE_REGISTER ON" }
  *) logic [1:0] dst_req_sync_chain;

  logic dst_req_sync_d;
  logic [WIDTH-1:0] dst_committed_data;
  logic [WIDTH-1:0] dst_pending_data;
  logic             dst_pending_valid;

  wire dst_req_sync = dst_req_sync_chain[1];
  wire dst_req_event = dst_req_sync ^ dst_req_sync_d;
  // At a request edge the next phase is the complement of the last one.
  // Select using the prior committed phase, not a synchronizer's first tap.
  wire [WIDTH-1:0] dst_payload = (BANKED && !dst_req_sync_d) ? src_pending_data : src_send_data;

  // An always-ready receiver can register a calculation on the held payload
  // alongside dst_valid. Only use that result when dst_valid is asserted.
  // The payload must reach the sampling register within one dst_clk period.
  generate
    if (SAMPLE_AHEAD) begin : gen_sample_ahead
      (* preserve *) logic [WIDTH-1:0] sample;
      always_ff @(posedge dst_clk)
        sample <= src_send_data;
      assign dst_data = sample;
      // synthesis translate_off
      always_ff @(posedge dst_clk) if (!dst_reset)
        assert(dst_accept) else $fatal(1, "SAMPLE_AHEAD requires an always-ready destination");
      // synthesis translate_on
    end else if (PRECOMMIT) begin : gen_precommit
      // Only the masked fields feed calculations sampled on the commit
      // edge. The others always come from the mailbox's own register.
      wire [WIDTH-1:0] preview = dst_req_event ? src_send_data : dst_committed_data;
      assign dst_data = (preview & PRECOMMIT_MASK) | (dst_committed_data & ~PRECOMMIT_MASK);
      // synthesis translate_off
      always_ff @(posedge dst_clk) if (!dst_reset)
        assert(dst_accept) else $fatal(1, "PRECOMMIT requires an always-ready destination");
      // synthesis translate_on
    end else if (NEXT_VALUE) begin : gen_next_value
      // For a consumer registering the value on the commit edge, with
      // backpressure. A new request has priority over a queued payload.
      // The consuming register must use the same synchronous dst_reset.
      // OFFER permits parallel evaluation before the acceptance decision.
      // The receiver then selects between this offer and its held value.
      assign dst_data = ((OFFER || dst_accept) && dst_req_event) ? src_send_data :
                        ((OFFER || dst_accept) && dst_pending_valid) ? dst_pending_data :
                        dst_committed_data;
    end else begin : gen_committed
      assign dst_data = dst_committed_data;
    end
  endgenerate

  always_ff @(posedge dst_clk) begin
    if (dst_reset) begin
      dst_req_sync_chain <= 2'b00;
      dst_req_sync_d     <= 1'b0;
      dst_ack_tgl        <= 1'b0;
      dst_committed_data <= RESET_VALUE;
      dst_valid          <= 1'b0;
      dst_pending_data   <= RESET_VALUE;
      dst_pending_valid  <= 1'b0;
    end else begin
      dst_req_sync_chain <= {dst_req_sync_chain[0], src_req_tgl};
      dst_req_sync_d     <= dst_req_sync;
      dst_valid          <= 1'b0;

      if (dst_req_event) begin
        dst_ack_tgl <= ~dst_ack_tgl;
        if (dst_accept) begin
          dst_committed_data <= dst_payload;
          dst_valid         <= 1'b1;
          dst_pending_valid <= 1'b0;
        end else begin
          dst_pending_data  <= dst_payload;
          dst_pending_valid <= 1'b1;
        end
      end else if (dst_accept && dst_pending_valid) begin
        dst_committed_data <= dst_pending_data;
        dst_valid         <= 1'b1;
        dst_pending_valid <= 1'b0;
      end
    end
  end

  assign dst_pending = dst_pending_valid;

endmodule

module cdc_snapshot #(
  parameter int WIDTH = 1,
  parameter logic [WIDTH-1:0] RESET_VALUE = '0
)(
  input  wire              src_clk,
  input  wire              src_reset,
  input  wire [WIDTH-1:0]  src_data,

  input  wire              dst_clk,
  input  wire              dst_reset,
  output wire [WIDTH-1:0]  dst_data,
  output wire              dst_valid
);

  cdc_bus_update #(
    .WIDTH(WIDTH),
    .RESET_VALUE(RESET_VALUE)
  ) update_inst (
    .src_clk,
    .src_reset,
    .src_data,
    .src_update(1'b1),
    .src_busy(),
    .dst_clk,
    .dst_reset,
    .dst_accept(1'b1),
    .dst_data,
    .dst_valid,
    .dst_pending()
  );

endmodule

// Three-stage level sampler with reset carried alongside the raw samples.
// Neither the input nor the first interstage path needs a reset mux.
module cdc_level_sample (
  input  wire dst_clk,
  input  wire dst_reset,
  input  wire async_in,
  output logic sync_out
);
  (*
  altera_attribute = {
    "-name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"; ",
    "-name DONT_MERGE_REGISTER ON; ",
    "-name PRESERVE_REGISTER ON" }
  *) logic [1:0] samples;
  logic [1:0] clears;

  always_ff @(posedge dst_clk) begin
    samples <= {samples[0], async_in};
    clears <= {clears[0], dst_reset};
    sync_out <= (dst_reset || |clears) ? 1'b0 : samples[1];
  end
endmodule

`default_nettype wire
