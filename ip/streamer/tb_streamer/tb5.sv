// Purpose: retriggering integration test for the top-level streamer.
//
// Checks that a sequence which pauses for retriggering behaves correctly when the trigger path
// is re-armed and resumed through the integrated streamer datapath.
// Retriggering test
// Rok Zitko, 2025

`timescale 1ns/1ps   // 1ns time unit, 1ps resolution

`include "../config.vh"

`default_nettype none

module tb_st_5;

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
  $strobe("t=%8.3f q_p=%b q_m=%b usd=%d fifoemp=%b st=%d armd=%b activ'd=%b used_o=%d dn=%b retrigreq=%b retrig=%b qo=%h va=%b",
    $realtime,
    dut.ct0.q_pattern[2:0], dut.ct0.q_mask[2:0], dut.ct0.used, dut.ct0.fifo_empty, dut.ct0.state,
    dut.trigger_armed, dut.trigger_activated, dut.fifo0.used, dut.done, dut.retrig_requested, dut.retrig,
    dut.fifo0.qout, dut.fifo0.qout_valid
);
end

reg [WIDTH_TRIGGER-1:0] trigger_in;
wire [WIDTH_DATA-1:0] qout;
wire qout_valid, done, buffer_error;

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
  .qout, .qout_valid, .done, .buffer_error,
  .streamer_clk(clk) // required for the offloading elements from trigger queue
);

int samples = 0;
bit pause_checked = 0;
bit checker_done = 0;
`include "check_inputs.svh"

always @(posedge clk) begin
  if (qout_valid) begin
    assert(samples < 12) else $fatal(1, "extra retrigger sample");
    assert(qout === WIDTH_DATA'((samples < 6) ? 32'h12345678 : 32'h87654321)) else
      $fatal(1, "retrigger sample %0d: got %h", samples, qout);
    samples++;
  end
end

initial begin
  wait(done === 1'b1);
  repeat (4) @(negedge clk);
  assert(samples == 12 && qout === '1 && !qout_valid && !buffer_error) else
    $fatal(1, "incorrect retrigger completion: samples=%0d qout=%h", samples, qout);
  checker_done = 1;
end

initial begin
  input_data <= 32'b0;
  input_valid <= 0;

  #10
  input_data <= { 32'b0011, 32'b0, WIDTH_DATA'(16'h0101) }; // trigger: 'b11 (trigger, final), mask, pattern
  input_valid <= 1;
  #1
  input_data <= { 32'h0, 32'h6, WIDTH_DATA'(32'h12345678) }; // 6 elements
  input_valid <= 1;
  #1
  input_data <= { 32'b1_0000_0000_0000_0000, 32'h1, {WIDTH_DATA{1'b1}} }; // retrig
  input_valid <= 1;
  #1
  input_data <= { 32'b0011, 32'b0, WIDTH_DATA'(16'h0202) }; // trigger: 'b11 (trigger, final), mask, pattern
  input_valid <= 1;
  #1
  input_data <= { 32'h0, 32'h6, WIDTH_DATA'(32'h87654321) }; // 6 elements
  input_valid <= 1;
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
  assert(samples == 0 && qout === 0 && !done) else $fatal(1, "output before first trigger");
  trigger_in <= 'b01;

  wait(samples == 6);
  wait(dut.trigger_armed === 1'b1);
  // The second program requires bit 1; the first trigger must not release it.
  repeat (5) begin
    @(negedge clk);
    assert(samples == 6 && !qout_valid && !done && qout === WIDTH_DATA'(32'h12345678)) else
      $fatal(1, "playback did not pause for retrigger");
  end
  pause_checked = 1;
  trigger_in <= 'b10;
  #1;
end

integer fh;

initial begin
  wait(pause_checked && checker_done);
  @(negedge clk);
  tb_require_scenario("trigger_activations", cov_activations, 2);
  tb_require_scenario("retrigger_consumed", cov_retriggers);
  tb_require_scenario("retrigger_pause_checked", pause_checked);
  tb_require_scenario("payload_samples", cov_payload, 12);
  tb_require_scenario("clean_completion", cov_completions);
  $display("SUCCESS");
  fh = $fopen("SUCCESS", "w");
  $fclose(fh);
`ifndef IVERILOG
  $set_coverage_db_name("run_st_5.ucdb");
`endif
  $finish;
end

initial #200 $fatal(1, "timeout: retrigger pause=%b samples=%0d completion=%b",
  pause_checked, samples, checker_done);

`include "scenarios.svh"
endmodule: tb_st_5
