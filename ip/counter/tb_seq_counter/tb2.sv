// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Rok Zitko

// Purpose: additional sequence-histogram counter scenario.
//
// Extends coverage of the bit-pattern histogram logic beyond the primary directed case.

// Test: rolling

`timescale 1ns/1ps   // 1ns time unit, 1ps resolution

`default_nettype none

module hello_world;

reg reset;
reg clk;

initial clk = 0;
always #0.5 clk = ~clk;

reg d, valid;
reg latch;
reg high_low;
reg [2:0] addr;
wire [31:0] result;

seq_counter #(
 .length(3),
 .width_addr(3),
 .rolling(1)
) dut (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(clk),
  .d_cdc_reset(reset),
  .reset,
  .d,
  .valid,
  .latch,
  .high_low,
  .addr,
  .result
);

// A one-bit window counts every sample, including consecutive hits on one bin.
wire [1:0] ones_result;
seq_counter #(
  .width_bus(2),
  .width_ctr(4)
) single_bit (
  .clk(clk),
  .clk_reset(reset),
  .d_clk(clk),
  .d_cdc_reset(reset),
  .reset,
  .d,
  .valid,
  .latch,
  .high_low,
  .addr(1'b1),
  .result(ones_result)
);

wire cov_input_bit = d, cov_latch = latch;
`include "../sample_coverage.svh"

always @(posedge clk) begin
  #0.01;
  $display("t=%t reset=%b d=%b valid=%b l=%d w=%b wr=%b ctr[0]=%d ctr_r[0]=%d ctr[7]=%d result=%d",
    $time, reset, d, valid, dut.l, dut.w, dut.wr, dut.ctr[0], dut.ctr_r[0], dut.ctr[7], result);
end

parameter LEN = 3*8;

task automatic write_serial;
  input logic [0:LEN-1] data; // bit vector to send (MSB first)
  integer i;
  begin
    @(posedge clk);
    valid <= 1'b1;
    for (i = 0; i < LEN; i++) begin
      d <= data[i];
      @(posedge clk);
    end
    valid <= 1'b0;
    d <= 1'bX;
  end
endtask

task automatic take_snapshot;
  @(negedge clk);
  latch <= 1;
  @(negedge clk);
  latch <= 0;
  repeat (12) @(posedge clk);
endtask

task automatic check;
  input logic [LEN-1:0] v;
  input logic [31:0] expected;
  begin
    addr <= v;
    #2;
    assert(result == expected) else begin
      $display("Mismatch: addr=%d result=%d expected=%d", v, result, expected);
      $fatal;
    end
    cov_read_checks++;
    cov_read_addresses[addr] = 1;
  end
endtask

int cov_ones_checks = 0;
task automatic check_ones(input logic [3:0] expected);
  logic [1:0] low;
  low = ones_result;
  high_low <= 1;
  #2;
  assert({ones_result, low} == expected)
    else $fatal(1, "ones=%d expected=%d", {ones_result, low}, expected);
  cov_ones_checks++;
  high_low <= 0;
endtask

logic [0:LEN-1] data;

initial begin
  reset <= 1;
  d <= 'bX;
  valid <= 0;
  latch <= 0;
  high_low <= 0;
  addr <= 0;
  data <= 'b000_001_010_011_100_101_110_111;
  #2;
  reset <= 0;
  #1;
  write_serial(data);
  // Latch on the third edge after the last sample. The snapshot sees the
  // counts before that edge's increment, excluding the final 1 and 111.
  repeat (2) @(posedge clk);
  take_snapshot();
  check(3'b111, 2);
  check_ones(11);

  take_snapshot();
  check(3'b000, 3);
  check(3'b001, 3);
  check(3'b010, 3);
  check(3'b011, 3);
  check(3'b100, 2);
  check(3'b101, 3);
  check(3'b110, 2);
  check(3'b111, 3); // sum=22=24-(length-1)
  check_ones(12);
  $display("series 1 ok");

  // The valid gap breaks the rolling window. The next 24 ones produce
  // 22 more triples and wrap the four-bit counter from 12 to 4.
  write_serial('1);
  repeat (4) @(posedge clk);
  take_snapshot();
  check(3'b111, 25);
  check_ones(4);

  tb_require_scenario("valid_samples", cov_samples, 2*LEN);
  tb_require_scenario("completed_bursts", cov_ends, 2);
  tb_require_scenario("snapshots", cov_latches, 3);
  tb_require_scenario("verified_results", cov_read_checks, 10);
  tb_require_scenario("single_bit_counts", cov_ones_checks, 3);
  for (int bin = 0; bin < 8; bin++) tb_require_scenario($sformatf("histogram_%0d", bin), cov_read_addresses[bin]);
  #2 $finish;
end

initial begin
  $timeformat(-9, 2, " ns", 20);
  $display("Hello world");
  #1000 $fatal(1, "timeout waiting for sequence counter checks");
end

endmodule: hello_world
