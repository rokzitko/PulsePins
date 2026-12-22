// Purpose: retriggering variant test for the top-level streamer.
//
// Covers a second retrigger timing/order scenario so the integrated retrigger path is exercised
// under more than one directed condition.
// Retriggering test
// Rok Zitko, 2025

`timescale 1ns/1ps   // 1ns time unit, 1ps resolution

`include "../config.vh"

`default_nettype none

module tb_st_5a;

reg clk;
reg reset;

initial clk = 1;
always #0.5 clk = ~clk;

initial begin
  reset <= 1;
  #3 reset <= 0;
end

// Interface
reg [WIDTH_TOTAL-1:0] input_data;
reg input_valid;
wire input_ready;

always @(posedge clk) begin
  $strobe("t=%8.3f q_p=%b q_m=%b usd=%d fifoemp=%b st=%d armd=%b activ'd=%b used_o=%d dn=%b retrigreq=%b retrig=%b q=%h v=%b rdreq=%b rdreq_nrr=%b",
    $realtime,
    dut.ct0.q_pattern[2:0], dut.ct0.q_mask[2:0], dut.ct0.used, dut.ct0.fifo_empty, dut.ct0.state,
    dut.trigger_armed, dut.trigger_activated, dut.fifo0.used, dut.done, dut.retrig_requested, dut.retrig,
    dut.fifo0.q, dut.fifo0.valid, dut.fifo0.rdreq, dut.fifo0.rdreq_nrr
);
end

reg [WIDTH_TRIGGER-1:0] trigger_in;
int boundary_checks = 0;

streamer dut(.clk, .reset, .input_data, .input_valid, .input_ready,
  .initial_value('0),
  .initial_reload(1'b0),
  .initial_value_streamer('0),
  .gate_enable('1),           // must be 1, because rdreq = trigger_activated && gate_enable
  .stop_on_buffer_error('0),  // must be set to 0 or 1
  .stop('0),                  // must be 0
  .trigger_enable(1'b1),
  .trigger_force(1'b0),
  .trigger_reset(1'b0),
  .trigger_in,
  .streamer_clk(clk) // required for the offloading elements from trigger queue
);

initial begin
  input_data <= 32'b0;
  input_valid <= 0;

  #10
  input_data <= { 32'b0011, 32'b0, WIDTH_DATA'(16'h0101) }; // trigger: 'b11 (trigger, final), mask, pattern
  input_valid <= 1;
  for (int i = 1; i <= 6; i++)
    #1 input_data <= { 32'h0, 32'h1, WIDTH_DATA'(32'h12345670 + i) };
  #1
  input_data <= { 32'b1_0000_0000_0000_0000, 32'h1, {WIDTH_DATA{1'b1}} }; // retrig
  input_valid <= 1;
  #1
  input_data <= { 32'b0011, 32'b0, WIDTH_DATA'(16'h0202) }; // trigger: 'b11 (trigger, final), mask, pattern
  input_valid <= 1;
  for (int i = 1; i <= 6; i++)
    #1 input_data <= { 32'h0, 32'h1, WIDTH_DATA'(32'h87654320 + i) };
  #1
  input_data <= { 32'h4, 32'h1, {WIDTH_DATA{1'b1}} }; // final
  input_valid <= 1;
  #1
  input_valid <= 0;
end

initial begin
  trigger_in <= 0;

  // First trigger at time 60
  #60;
  trigger_in <= 'b01;

  // Second trigger at time 80
  #20;
  trigger_in <= 'b10;
  #1;
end

initial begin
  #87;
  #1ps;
  assert(dut.fifo0.q == WIDTH_DATA'(32'h87654326)) else $fatal;
  boundary_checks++;
  #1;
  assert(dut.fifo0.q == '1) else $fatal;
  boundary_checks++;
end

integer fh;

initial begin
  #100;
  tb_require_scenario("trigger_activations", cov_activations, 2);
  tb_require_scenario("retrigger_consumed", cov_retriggers);
  tb_require_scenario("payload_samples", cov_payload, 12);
  tb_require_scenario("boundary_checks", boundary_checks, 2);
  tb_require_scenario("clean_completion", cov_completions);
  $display("SUCCESS");
  fh = $fopen("SUCCESS", "w");
  $fclose(fh);
`ifndef IVERILOG
  $set_coverage_db_name("run_st_5a.ucdb");
`endif
  $finish;
end

`include "scenarios.svh"
endmodule: tb_st_5a
